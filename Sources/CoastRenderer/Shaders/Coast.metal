#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;

constant float pi = 3.14159265359;
constexpr sampler volumeSampler(coord::normalized, address::repeat, filter::linear);
constexpr sampler imageSampler(coord::normalized, address::clamp_to_edge, filter::linear);
constexpr sampler cloudSampler(coord::normalized, s_address::repeat, t_address::clamp_to_edge, filter::linear);
constexpr sampler shadowSampler(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::less_equal);
constexpr sampler stoneSampler(coord::normalized, address::repeat, filter::linear, mip_filter::linear, max_anisotropy(4));
constexpr sampler skySampler(coord::normalized, s_address::repeat, t_address::clamp_to_edge, filter::linear, mip_filter::linear);

struct Frame {
    float4x4 vp, inverseVP, lightVP;
    float4 eyeTime;        // world-space eye and elapsed animation seconds
    float4 sunClarity;     // surface-to-sun direction and optical clarity
    float4 weather;        // wind strength, cloud coverage, seed phase, mirrored pass
    float4 daylight;       // photographed sun longitude and elevation, indirect lighting enabled
    float4 windDomain;     // wind exposure map centre and inverse span
};
struct Vertex { float4 positionMaterial, normalShade; };
struct LandIn {
    float4 clip [[position]];
    float3 world [[centroid_perspective]], normal [[centroid_perspective]];
    float shade [[centroid_perspective]], material [[centroid_perspective]];
    float4 indirect;
};
struct ScreenIn { float4 clip [[position]]; float2 uv; };
struct ShadowIn { float4 clip [[position]]; float2 materialUV; float coverage; };

uint hash32(uint x) {
    x = (x ^ (x >> 16)) * 0x7feb352du;
    x = (x ^ (x >> 15)) * 0x846ca68bu;
    return x ^ (x >> 16);
}
kernel void seedNoise(texture3d<float, access::write> volume [[texture(0)]],
                      constant uint &seed [[buffer(0)]], uint3 id [[thread_position_in_grid]]) {
    if (any(id >= uint3(volume.get_width(), volume.get_height(), volume.get_depth()))) return;
    uint h = hash32(id.x + 64u * (id.y + 64u * id.z) + seed);
    volume.write(float4(h & 255u, (h >> 8) & 255u, (h >> 16) & 255u, h >> 24) / 255.0, id);
}
float noise3(texture3d<float> tex, float3 p) {
    return tex.sample(volumeSampler, (p + 0.5) / 64.0, level(0)).r;
}
float fbm(texture3d<float> tex, float3 p) {
    float v = 0.53 * noise3(tex, p);
    p = p.yzx * 2.04 + float3(7.1, 13.6, 4.3);
    v += 0.27 * noise3(tex, p);
    p = p.zxy * 2.11 + float3(-4, 2.8, 11);
    return v + 0.135 * noise3(tex, p) + 0.065 * noise3(tex, p * 2.09 + 3.2);
}

float cloudDensity(texture3d<float> noise, float3 p, float cover) {
    float y = (p.y - 1.25) / 1.85;
    float edge = smoothstep(0.015, 0.17, y) * (1.0 - smoothstep(0.42, 1.0, y));
    float macro = noise3(noise, float3(p.x * 0.28, 2.7, p.z * 0.28));
    float shape = fbm(noise, p * float3(1.18, 1.85, 1.18));
    float threshold = 0.775 - cover * 0.18 + 0.61 * (0.54 - macro);
    return saturate((shape - threshold + 0.060 * edge) * 7.6) * edge;
}
// Integrate a shallow cloud slab once per seed. RG stores scattered light and transmittance.
kernel void bakeClouds(texture3d<float> noise [[texture(0)]], texture2d<float, access::write> sky [[texture(1)]],
                       constant Frame &f [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
    if (id.x >= sky.get_width() || id.y >= sky.get_height()) return;
    float2 uv = (float2(id) + 0.5) / float2(sky.get_width(), sky.get_height());
    float angle = (uv.x - 0.5) * 2.0 * pi, y = max(0.045, uv.y);
    float h = sqrt(1. - y*y);
    float3 ray = float3(cos(angle)*h, y, sin(angle)*h);
    float step = 1.85 / (24.0 * y), trans = 1., light = 0.;
    for (int i = 0; i < 24; ++i) {
        float3 p = ray * (1.25 / y + (float(i) + 0.5) * step);
        float d = cloudDensity(noise, p, f.weather.y);
        if (d < 0.001) continue;
        float3 sun = f.sunClarity.xyz;
        float block = cloudDensity(noise, p + sun * 0.24, f.weather.y) * 0.70
                    + cloudDensity(noise, p + sun * 0.69, f.weather.y) * 0.30;
        float visibility = 0.49 + 0.66 * exp(-block * 2.9);
        float absorbed = 1.0 - exp(-d * step * 3.2);
        light += trans * absorbed * visibility;
        trans *= 1.0 - absorbed;
        if (trans < 0.025) break;
    }
    float fade = smoothstep(0.018, 0.11, uv.y);
    sky.write(float4(light * fade, mix(1., trans, fade), 0., 1.), id);
}

float3 sunTint(float elevation) {
    return mix(float3(1.0, 0.72, 0.43), float3(1.0, 0.961, 0.86), smoothstep(0.19, 0.80, elevation));
}
// Reflect the panorama about the solar meridian. Remap latitude on either side of the
// solar elevation so the horizon and zenith stay fixed for every time of day.
float3 skyRadiance(float3 ray, float3 sun, float2 atlasSun, texture2d<float> sky, float lod) {
    float u = atlasSun.x - (atan2(ray.z, ray.x) - atan2(sun.z, sun.x)) / (2. * pi);
    float h = asin(clamp(ray.y, 0., 1.)), solar = asin(clamp(sun.y, 0.08, 0.98));
    float latitude = h < solar ? h * atlasSun.y / solar
                              : atlasSun.y + (h - solar) * (0.5*pi - atlasSun.y) / (0.5*pi - solar);
    float3 radiance = sky.sample(skySampler, float2(u, 1. - latitude / (pi * 0.5)), level(lod)).rgb;
    float clear = smoothstep(0.10, 0.46, (radiance.b-radiance.r) / max(0.01,radiance.b));
    float circumsolar = smoothstep(0.48,0.94,dot(ray,sun));
    float bright = smoothstep(0.69,1.68,dot(radiance,float3(0.2126,0.7152,0.0722)));
    clear *= 1. - 0.86*max(circumsolar,bright);
    float elevation = smoothstep(0.012, 0.24, ray.y);
    return radiance * mix(float3(1.), float3(0.17,0.82,1.38), clear*elevation);
}
float3 atmosphere(float3 ray, constant Frame &f, texture2d<float> clouds, texture2d<float> daylight, float lod = 0.) {
    float3 sun = f.sunClarity.xyz;
    float3 sky = skyRadiance(ray, sun, f.daylight.xy, daylight, lod);
    float elevation = saturate(ray.y), mu = saturate(dot(sun, ray));
    float warm = (1. - smoothstep(0.20, 0.79, sun.y)) * (0.27 + 0.73 * mu * mu);
    sky *= mix(float3(0.91, 0.97, 1.03), float3(1.10, 0.90, 0.74), warm);
    float drift = sin(f.eyeTime.w * 0.0015) * 0.003;
    float2 uv = float2(atan2(ray.z, ray.x) / (2.*pi) + 0.5 + drift, elevation);
    float2 layer = clouds.sample(cloudSampler, uv).rg;
    float3 bank = sky * layer.y + layer.x * mix(float3(0.94, 0.98, 1.0), sunTint(sun.y), 0.43);
    return mix(sky, bank, max(0., f.weather.y - 0.28) * 0.52);
}

vertex ScreenIn screenVertex(uint id [[vertex_id]]) {
    float2 p = float2(id == 1 ? 3. : -1., id == 2 ? 3. : -1.);
    return {float4(p, 1., 1.), p * float2(0.5, -0.5) + 0.5};
}
float3 rayAt(float2 uv, constant Frame &f) {
    float4 p = f.inverseVP * float4(uv * float2(2., -2.) + float2(-1., 1.), 0.95, 1.);
    return normalize(p.xyz / p.w - f.eyeTime.xyz);
}
fragment float4 skyFragment(ScreenIn in [[stage_in]], constant Frame &f [[buffer(1)]],
                            texture2d<float> clouds [[texture(2)]], texture2d<float> detail [[texture(9)]]) {
    return float4(atmosphere(rayAt(in.uv, f), f, clouds, detail), 4096.);
}
vertex LandIn landVertex(uint id [[vertex_id]], const device Vertex *vertices [[buffer(0)]],
                         constant Frame &f [[buffer(1)]]) {
    Vertex v = vertices[id];
    float3 p = v.positionMaterial.xyz;
    return {f.vp * float4(p, 1.), p, v.normalShade.xyz, v.normalShade.w, v.positionMaterial.w, float4(0,0,0,1)};
}
vertex LandIn litLandVertex(uint id [[vertex_id]], const device Vertex *vertices [[buffer(0)]],
                            constant Frame &f [[buffer(1)]], const device half4 *light [[buffer(2)]]) {
    Vertex v = vertices[id];
    float3 p = v.positionMaterial.xyz;
    return {f.vp * float4(p, 1.), p, v.normalShade.xyz, v.normalShade.w, v.positionMaterial.w, float4(light[id])};
}
// Fade grazing projections. The overhead survey sees the top of the foliage, so use it from above.
float treeSliceVisibility(float atlasV, float2 yaw, float3 direction) {
    float3 aligned = float3(abs(dot(direction.xz,float2(-yaw.y,yaw.x))),abs(dot(direction.xz,yaw)),max(0.,direction.y));
    uint axis = uint(atlasV*9.) % 3;
    return smoothstep(0.16,0.49,aligned[axis]/max(0.01,max(aligned.x,max(aligned.y,aligned.z))));
}
vertex ShadowIn shadowVertex(uint id [[vertex_id]], const device Vertex *vertices [[buffer(0)]],
                             constant Frame &f [[buffer(1)]]) {
    Vertex v = vertices[id];
    float material = v.positionMaterial.w;
    float coverage = int(material) == 8 ? treeSliceVisibility((material-8.)*2.,normalize(v.normalShade.xz),f.sunClarity.xyz) : 1.;
    return {f.lightVP * float4(v.positionMaterial.xyz, 1.), float2(v.normalShade.w, material), coverage};
}
fragment void shadowCutout(ShadowIn in [[stage_in]], texture2d<float> foliage [[texture(7)]], texture2d<float> tree [[texture(16)]]) {
    if (in.materialUV.y >= 7.99 && in.materialUV.y < 8.51 && tree.sample(stoneSampler, float2(in.materialUV.x, (in.materialUV.y - 8.) * 2.)).a * in.coverage < 0.37) discard_fragment();
    if (in.materialUV.y >= 4.99 && in.materialUV.y < 5.51 && foliage.sample(stoneSampler, float2(in.materialUV.x, (in.materialUV.y - 5.) * 2.)).a < 0.32) discard_fragment();
}
float shadowAt(float3 p, float3 n, constant Frame &f, depth2d<float> shadow) {
    float4 q = f.lightVP * float4(p + n * 0.055, 1.);
    float2 uv = q.xy * float2(0.5, -0.5) + 0.5;
    if (any(uv < 0.) || any(uv > 1.)) return 1.;
    float2 pixel = 0.8 / float2(shadow.get_width(), shadow.get_height());
    float z = q.z - 0.00020;
    return 0.25 * (shadow.sample_compare(shadowSampler, uv + pixel * float2(-0.62, -0.70), z)
                 + shadow.sample_compare(shadowSampler, uv + pixel * float2(0.74, -0.51), z)
                 + shadow.sample_compare(shadowSampler, uv + pixel * float2(-0.49, 0.68), z)
                 + shadow.sample_compare(shadowSampler, uv + pixel * float2(0.64, 0.83), z));
}

float causticWeb(texture3d<float> noise, float3 p, float time) {
    time *= 0.57;
    float2 q = float2(0.83 * p.x - 0.56 * p.z, 0.56 * p.x + 0.83 * p.z) * float2(2.62,2.23);
    float2 warp = noise.sample(volumeSampler, float3(q * 0.63, time * 0.17) / 64., level(0)).rg;
    q += warp * 1.37 + float2(0.055, -0.048) * time;
    int2 cell = int2(floor(q));
    float2 local = fract(q);
    float nearest = 9., second = 9.;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            int2 c = cell + int2(x,y);
            uint h = hash32(as_type<uint>(c.x) * 197921u ^ as_type<uint>(c.y) * 7919u);
            float2 phase = float2(h & 65535u, h >> 16) * (2.*pi/65536.);
            float2 d = float2(x,y) + 0.5 + 0.34 * sin(phase + time * float2(0.24,0.19)) - local;
            float dist = dot(d,d);
            if (dist < nearest) { second = nearest; nearest = dist; }
            else second = min(second, dist);
        }
    }
    float edge = sqrt(second) - sqrt(nearest);
    return exp(-edge * edge * 410.) * (0.48 + 0.74 * warp.y);
}
float reefMask(texture3d<float> noise, float3 p) {
    float m = fbm(noise, p * float3(0.28, 0.13, 0.24));
    float large = noise3(noise, p * 0.095 + float3(0, 8.2, 0));
    return smoothstep(0.428, 0.555, m * 0.69 + large * 0.31);
}

float4 materialSample(texture2d<float> tex, float2 uv, float secondarySpan, float tilesPerMetre) {
    if (secondarySpan <= 0.) return tex.sample(stoneSampler, uv);
    float lod = log2(max(1., secondarySpan * float(tex.get_width()) * tilesPerMetre));
    return tex.sample(stoneSampler, uv, level(lod));
}

float dissolutionRunnels(texture3d<float> noise, float3 p) {
    float bend = noise3(noise, p * 0.43);
    float3 q = float3(p.x + 0.13*p.y, p.z - 0.086*p.y, p.y*0.115) + bend * float3(0.48, -0.39, 0.21);
    float parent = abs(noise3(noise, q * 2.9) - 0.50);
    float hairline = abs(noise3(noise, q * 8.3 + bend) - 0.46);
    return 0.056 * smoothstep(0.025, 0.23, parent) + 0.019 * smoothstep(0.025, 0.18, hairline);
}
struct Materials {
    texture2d<float> cliff, leaves, reef, cliffNormal, cliffARM, shore, shoreNormal, sand, sandNormal, tree, treeNormals, outcrop, outcropNormal, jointColor, jointDetail, flutes;
};
float3 triSample(texture2d<float> tex, float3 q, float3 w, float span, float scale) {
    return w.x * materialSample(tex, float2(q.z, -q.y), span, scale).rgb
         + w.y * materialSample(tex, q.xz, span, scale).rgb
         + w.z * materialSample(tex, float2(q.x, -q.y), span, scale).rgb;
}
// The OpenGL normal maps encode positive green toward the top row of the image.
float3 triPerturb(texture2d<float> tex, float3 q, float3 w, float span, float scale) {
    float3 a = materialSample(tex, float2(q.z, -q.y), span, scale).xyz * 2. - 1.;
    float3 b = materialSample(tex, q.xz, span, scale).xyz * 2. - 1.;
    float3 c = materialSample(tex, float2(q.x, -q.y), span, scale).xyz * 2. - 1.;
    return float3(0., a.y, a.x) * w.x / max(0.38, a.z)
         + float3(b.x, 0., -b.y) * w.y / max(0.38, b.z)
         + float3(c.x, c.y, 0.) * w.z / max(0.38, c.z);
}
struct JointSample {
    float3 color, slope;
    float height, sunVisibility, crevice;
};

// Intersect the viewing ray with a small shell around the surveyed fracture surface.
// Choose one projection for the march, then blend all three for the material evaluation.
float2 jointUV(float3 p, uint axis) {
    return axis == 0 ? float2(p.z, -p.y) : (axis == 1 ? p.xz : float2(p.x, -p.y));
}
float3 jointSpace(float3 p) { return float3(p.x + 0.13*p.y, p.y, p.z - 0.09*p.y) / 4.3; }
float2 jointSlopes(float2 packed) {
    float2 xy = 2. * packed - 1.;
    return xy / sqrt(max(0.14, 1. - dot(xy,xy)));
}
JointSample sampleJoints(float3 p, float3 base, float3 w, float tint, float3 eye, float3 sun,
                         float span, texture2d<float> color, texture2d<float> relief, texture2d<float> flutes) {
    float3 offset = float3(tint*2.1, tint*0.31, -tint);
    float3 q = jointSpace(p) + offset;
    const float fluteScale = 4.3/7.2;
    uint axis = w.x > w.y && w.x > w.z ? 0 : (w.y > w.z ? 1 : 2);
    float strongest = w[axis], second = max(w[(axis+1)%3], w[(axis+2)%3]);
    float resolved = (1. - smoothstep(0.031,0.10,span)) * smoothstep(0.025,0.39,strongest-second);
    float lod = log2(max(1., span * float(relief.get_width()) / 4.3));
    float fluteLOD = log2(max(1., span * float(flutes.get_width()) / 7.2));
    float sunVisibility = 1.;
    if (resolved > 0.02) {
        float ndv = dot(base, eye);
        float3 travel = jointSpace(eye-base*ndv) * (0.18*resolved / max(0.34,abs(ndv)));
        float3 start = q + travel*0.5;
        float2 uv = jointUV(mix(offset,start,fluteScale),axis), parallax = jointUV(travel,axis)*fluteScale;
        float previous = 1. - flutes.sample(stoneSampler, uv, level(fluteLOD)).b;
        float depth = 1.;
        for (int i = 1; i <= 7; ++i) {
            float d = float(i)/7.;
            float residual = 1. - flutes.sample(stoneSampler, uv-parallax*d, level(fluteLOD)).b - d;
            if (residual <= 0.) {
                depth = d - (1./7.) * saturate(-residual / max(0.001, previous-residual));
                break;
            }
            previous = residual;
        }
        q = start - travel*depth;
        float ndl = dot(base,sun);
        if (ndl > 0.02) {
            float3 lightStep = jointSpace(sun-base*ndl) * (0.24 / max(0.23,ndl));
            float2 hitUV = jointUV(mix(offset,q,fluteScale),axis), towardSun = jointUV(lightStep,axis)*fluteScale;
            float blockage = 0.;
            for (int i = 1; i <= 3; ++i) {
                float rise = float(i)*0.085;
                float raised = flutes.sample(stoneSampler, hitUV+towardSun*rise, level(fluteLOD)).b;
                blockage = max(blockage, raised - (1. - depth + rise));
            }
            sunVisibility -= 0.66 * resolved * smoothstep(0.015,0.11,blockage);
        }
    }
    float3 a = relief.sample(stoneSampler, jointUV(q,0), level(lod)).rgb;
    float3 b = relief.sample(stoneSampler, jointUV(q,1), level(lod)).rgb;
    float3 c = relief.sample(stoneSampler, jointUV(q,2), level(lod)).rgb;
    float3 fluted = mix(offset,q,fluteScale);
    float3 fx = flutes.sample(stoneSampler, jointUV(fluted,0), level(fluteLOD)).rgb;
    float3 fy = flutes.sample(stoneSampler, jointUV(fluted,1), level(fluteLOD)).rgb;
    float3 fz = flutes.sample(stoneSampler, jointUV(fluted,2), level(fluteLOD)).rgb;
    float2 sx = jointSlopes(a.rg)*0.37 + jointSlopes(fx.rg);
    float2 sy = jointSlopes(b.rg)*0.37 + jointSlopes(fy.rg);
    float2 sz = jointSlopes(c.rg)*0.37 + jointSlopes(fz.rg);
    float3 slope = w.x * float3(0.,sx.y,sx.x) + w.y * float3(sy.x,0.,-sy.y) + w.z * float3(sz.x,sz.y,0.);
    // Transform the material-space gradient through the joint dip.
    slope.y += 0.13*slope.x - 0.09*slope.z;
    float3 mineral = triSample(color,q,w,span,1./4.3);
    float coarse = max(5.4,lod+2.);
    float3 localTone = w.x*color.sample(stoneSampler,jointUV(q,0),level(coarse)).rgb
                     + w.y*color.sample(stoneSampler,jointUV(q,1),level(coarse)).rgb
                     + w.z*color.sample(stoneSampler,jointUV(q,2),level(coarse)).rgb;
    const float3 luma = float3(0.2126,0.7152,0.0722);
    float crevice = 1. - smoothstep(0.34,0.95,(0.012+dot(mineral,luma))/(0.012+dot(localTone,luma)));
    return {mineral, slope, dot(w,float3(fx.b,fy.b,fz.b)), sunVisibility, crevice};
}
float solutionSlot(float3 p, float tint, float span) {
    float a = 0.38 + 2.46*tint;
    float2 strike = float2(cos(a),sin(a));
    float crossStrike = dot(p.xz,float2(-strike.y,strike.x));
    float bend = 0.13*sin(p.y*0.46 + crossStrike*0.21) + 0.047*sin(crossStrike*1.83 + p.y*0.91);
    float q = (dot(p.xz,strike) + (0.08-0.22*tint)*p.y + bend) / 0.94 + 8.*tint;
    float bed = floor(q), centre = 0.5 + 0.24*sin(bed*4.61 + tint*7.);
    float d = abs(fract(q)-centre)*0.94;
    float open = smoothstep(-0.70,0.61,sin(1.78*bed + 0.41*crossStrike + 0.31*p.y + tint*6.));
    return open * (1. - smoothstep(0.012,0.13+min(0.065,span),d));
}
// Continuous crowns fill the spaces between the individually rooted foreground trees.
float4 canopyLobes(float3 p, float phase) {
    float2 q = (p.xz + 0.48*p.y*float2(0.63,-0.79)) * 0.94;
    int2 cell = int2(floor(q));
    float high = -9., next = -9., pigment = 0.;
    float2 normal = 0.;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            int2 c = cell + int2(x,y);
            uint h = hash32(as_type<uint>(c.x)*19891u ^ as_type<uint>(c.y)*65447u ^ uint(phase*137.));
            float2 centre = 0.17 + 0.66*float2(h & 255u,(h>>8)&255u)/255.;
            float2 v = fract(q) - float2(x,y) - centre;
            float height = 0.78 + 0.52*float((h>>16)&255u)/255. - dot(v,v)*1.67;
            if (height > high) {
                next = high;
                high = height;
                normal = v * 1.9;
                pigment = float(h>>24)/255.;
            } else { next = max(next,height); }
        }
    }
    return float4(normal, smoothstep(-0.06,0.69,high-next), pigment);
}
float4 surfaceRadiance(LandIn in, float3 facet, constant Frame &f, texture3d<float> noise, depth2d<float> shadow,
                       Materials maps, float secondarySpan, float3 outgoing, float3 scanTangent, float3 scanBitangent, thread float &coverage) {
    bool secondary = secondarySpan > 0.;
    float3 p = in.world;
    if (f.weather.w > 0.5 && p.y < -0.075) discard_fragment();
    bool chart = f.weather.w < -0.5;
    if (chart && p.y > 0.09) discard_fragment();
    float3 n = normalize(in.normal), sun = f.sunClarity.xyz;
    float distance = length(p - f.eyeTime.xyz);
    float3 albedo;
    float ao = in.shade, tint = fract(in.material) / 0.75;
    int material = int(in.material + 0.001);
    float leaves = 0.0, roughness = 0.88, reliefSun = 1.;
    if (material == 8) {
        float2 uv = float2(in.shade, (in.material-8.)*2.);
        float4 tree = materialSample(maps.tree, uv, secondarySpan, 0.22);
        if (!secondary) {
            tree.a *= treeSliceVisibility(uv.y,normalize(n.xz),outgoing);
            coverage = smoothstep(0.095,0.64,tree.a);
            if (f.daylight.w <= 1. && tree.a < 0.37) discard_fragment();
        }
        float3 packed = materialSample(maps.treeNormals, uv, secondarySpan, 0.22).rgb;
        float2 oct = packed.rg * 2. - 1.;
        float3 leafN = float3(oct.x, 1. - abs(oct.x) - abs(oct.y), oct.y);
        leafN.xz += select(float2(1.), float2(-1.), oct >= 0.) * saturate(-leafN.y);
        float2 yaw = normalize(n.xz);
        float spread = n.y / max(0.01, length(n.xz));
        float2 horizontal = float2(leafN.x*yaw.x - leafN.z*yaw.y, leafN.x*yaw.y + leafN.z*yaw.x);
        n = normalize(float3(horizontal.x, leafN.y * spread, horizontal.y));
        float green = saturate((tree.g - tree.r + 0.014) * 14.);
        float flush = noise3(noise, p * 0.53) * green;
        albedo = tree.rgb * mix(float3(0.94,0.92,0.86), float3(1.04+0.37*flush,1.26,0.73), green);
        albedo += green * packed.b * float3(0.041,0.074,0.006);
        ao = 0.49 + 0.51*packed.b;
        leaves = green * (0.39 + 0.22*packed.b);
    } else if (material == 9) {
        float2 uv = float2(in.shade, (in.material - 9.) * 2.);
        float3 survey = materialSample(maps.outcrop, uv, secondarySpan, 0.11).rgb;
        float3 sampled = materialSample(maps.outcropNormal, uv, secondarySpan, 0.11).rgb * 2. - 1.;
        float3 r = scanTangent * sampled.x - scanBitangent * sampled.y;
        n = normalize(n * max(0.32, sampled.z) + r - n * dot(n, r));
        float lum = dot(survey, float3(0.2126,0.7152,0.0722));
        albedo = mix(survey, lum * float3(0.96,1.0,1.035), 0.48);
        float wet = 1. - smoothstep(0.08, 1.12, p.y + (lum-0.28)*0.47);
        albedo *= 1.24 - 0.67 * wet;
        roughness = mix(0.78, 0.21, wet);
        ao = 0.98;
    } else if (material == 5) {
        float4 spray = materialSample(maps.leaves, float2(in.shade, (in.material - 5.) * 2.), secondarySpan, 1.6);
        if (!secondary) {
            coverage = smoothstep(0.06,0.60,spray.a);
            if (f.daylight.w <= 1. && spray.a < 0.32) discard_fragment();
        }
        float mottling = noise3(noise, p * 2.0);
        albedo = spray.rgb * mix(float3(0.79, 0.96, 0.48), float3(1.15, 1.19, 0.69), mottling);
        ao = 0.74 + 0.22 * mottling;
        leaves = 0.53;
    } else if (material == 7) {
        float cluster = fbm(noise, p * float3(1.22,0.96,1.17));
        float patch = noise3(noise, p*0.115);
        float rock = max(1.-smoothstep(0.34,0.67,n.y+(patch-0.5)*0.47),1.-smoothstep(0.19,1.57,p.y));
        float4 crown = canopyLobes(p,f.weather.z);
        float flush = saturate(0.21 + 0.40*crown.w + 0.38*patch + 0.28*(cluster-0.5));
        float3 forest = mix(float3(0.012,0.036,0.020), float3(0.133,0.183,0.049), flush*flush);
        float4 sprig = materialSample(maps.leaves, (p.xz+p.y*float2(0.39,-0.64))*0.61, secondarySpan,0.61);
        forest = mix(forest,sprig.rgb*float3(0.58,0.66,0.46),sprig.a*0.29);
        float3 w = pow(abs(n),float3(4.));
        w /= max(0.001,w.x+w.y+w.z);
        float3 stone = triSample(maps.jointColor,jointSpace(p),w,secondarySpan,1./4.3);
        float grey = dot(stone,float3(0.2126,0.7152,0.0722));
        stone = mix(grey*float3(0.87,0.92,0.88),stone,0.10)*(0.54+0.51*cluster);
        albedo = mix(forest*(0.63+0.70*cluster),stone,rock);
        float3 slope = float3(crown.x,0.,crown.y);
        n = normalize(n + (slope-n*dot(n,slope))*(0.56-0.44*rock));
        ao *= mix(0.49,1.,crown.z);
        leaves = (1.-rock)*0.16;
    } else if (material == 6) {
        float3 coral = materialSample(maps.reef, (p.xz + p.y * float2(0.57, -0.44)) * 0.36, secondarySpan, 0.36).rgb;
        albedo = coral * float3(0.91, 0.98, 0.79);
    } else if (material == 1 || material == 2) {
        if (dot(facet, n) < 0.) facet = -facet;
        float3 base = normalize(mix(n, facet, 0.33));
        float3 w = pow(abs(n), float3(4.));
        w /= max(0.001, w.x + w.y + w.z);
        const float macroScale = 1. / 16., microScale = 1. / 1.5;
        float3 offset = float3(tint, -tint, tint * 0.72);
        float3 q = p * macroScale + offset, fine = p * microScale + offset.zxy;
        float span = secondary ? secondarySpan : max(0.0004, max(length(dfdx(p)),length(dfdy(p))));
        JointSample joints = sampleJoints(p,base,w,tint,outgoing,sun,span,maps.jointColor,maps.jointDetail,maps.flutes);
        float3 survey = triSample(maps.cliff, q, w, secondarySpan, macroScale);
        float3 arm = triSample(maps.cliffARM, q, w, secondarySpan, macroScale);
        float3 close = triSample(maps.shore, fine, w, secondarySpan, microScale);
        float luminance = dot(survey, float3(0.2126, 0.7152, 0.0722));
        float moss = smoothstep(0.072, 0.20, (survey.g - survey.b) / (0.04 + survey.r + survey.g + survey.b));
        float growth = smoothstep(0.9, 3.4, p.y) * (0.72 + 0.28 * saturate(n.y + 0.2));
        float3 mineral = mix(luminance * float3(0.99, 1.01, 1.03), survey, 0.18) * 1.31 + 0.018;
        albedo = mix(mineral, survey * float3(0.77, 1.16, 0.78), moss * growth * 0.47);
        float grain = dot(close, float3(0.21,0.72,0.07));
        float jointLum = dot(joints.color,float3(0.2126,0.7152,0.0722));
        float exposure = 1. - moss * growth * 0.47;
        float3 carbonate = mix(jointLum * float3(1.01,1.0,0.98), joints.color, 0.30);
        albedo = mix(albedo, carbonate * (0.73 + 0.65*luminance), 0.77*exposure);
        albedo *= (0.84 + 0.34 * clamp(grain / 0.22, 0., 1.8)) * mix(0.61,1.03,smoothstep(0.20,0.49,joints.height));
        float slot = solutionSlot(p,tint,span) * (1.-w.y);
        // Fresh carbonate shows on projecting ribs. Recesses retain darker weathered stone.
        float rib = smoothstep(0.30,0.66,joints.height) * (1.-0.38*joints.crevice) * (1.-0.57*slot);
        float3 chalk = float3(0.83,0.82,0.79) * (0.84 + 0.31*grain + 0.24*luminance);
        albedo = mix(albedo, chalk, exposure*(0.14 + 0.85*rib));
        albedo *= mix(float3(0.74,0.77,0.79),float3(1.24,1.27,1.30),smoothstep(0.31,0.63,joints.height));
        albedo *= (1. - 0.29*joints.crevice) * (1.-0.36*slot);
        ao *= 1. - 0.24*max(joints.crevice,slot);
        ao = mix(ao,1.,0.30*rib*exposure);
        reliefSun = mix(joints.sunVisibility,1.,0.30*rib);
        float3 relief = triPerturb(maps.cliffNormal, q, w, secondarySpan, macroScale) * 0.29
                      + joints.slope * (1.04*exposure)
                      + triPerturb(maps.shoreNormal, fine, w, secondarySpan, microScale) * 0.15;
        n = normalize(base + relief - base * dot(base, relief));
        float3 drainage = float3(p.x + 0.075 * p.y, p.y * 0.18, p.z - 0.12 * p.y);
        float rivulet = fbm(noise, drainage * 2.33 + noise3(noise, p * 0.41) * 0.39);
        float patina = (1. - smoothstep(0.26,0.56,joints.height)) * smoothstep(0.35,0.70,rivulet);
        albedo *= mix(float3(1.),float3(1.13,0.84,0.57),patina*0.74);
        albedo *= 0.82 + 0.32 * smoothstep(0.31, 0.64, rivulet);
        float runnelStep = clamp(distance * 0.00053, 0.024, 0.095);
        float3 t = normalize(cross(base, abs(base.y) < 0.87 ? float3(0,1,0) : float3(1,0,0))), b = cross(base,t);
        float runnel = dissolutionRunnels(noise, p);
        float2 slope = float2(dissolutionRunnels(noise, p + t*runnelStep), dissolutionRunnels(noise, p + b*runnelStep)) - runnel;
        n = normalize(n - (slope.x*t + slope.y*b) * 0.28 / runnelStep);
        albedo *= 0.76 + 0.24 * smoothstep(0.018, 0.065, runnel);
        float tide = p.y + (grain - 0.22) * 0.75;
        float wet = 1. - smoothstep(0.08, 1.02, tide);
        float stain = exp(-pow((tide - 1.03 - 0.37*rivulet) / 0.49, 2.));
        albedo *= mix(float3(1.), float3(1.08,0.77,0.48), stain * (0.42 + 0.53*rib));
        albedo *= mix(1., 0.33, wet);
        ao *= mix(0.66, 1., arm.r);
        roughness = mix(clamp(arm.g, 0.30, 0.94), 0.19, wet);
        if (material == 2) {
            float soil = smoothstep(0.38,0.79,base.y) * smoothstep(0.21,1.6,p.y);
            float litter = fbm(noise,p*2.44);
            albedo = mix(albedo,mix(float3(0.050,0.042,0.018),float3(0.135,0.147,0.053),litter),soil*0.77);
        }
    } else if (material == 0) {
        float micro = noise3(noise, p * 12.4), dune = fbm(noise, p * 0.69);
        float sandRipple = sin(p.x * 4.8 + p.z * 2.0 + dune * 7.0);
        float3 sand = mix(float3(0.55, 0.454, 0.326), float3(0.82, 0.737, 0.61), dune);
        float2 sandUV = p.xz / 3. + float2(f.weather.z * 0.13, -f.weather.z * 0.07);
        float3 beach = materialSample(maps.sand, sandUV, secondarySpan, 1./3.).rgb;
        float3 sandN = materialSample(maps.sandNormal, sandUV, secondarySpan, 1./3.).xyz * 2. - 1.;
        float gravel = dot(beach, float3(0.21, 0.72, 0.07));
        float shell = smoothstep(0.19, 0.42, gravel);
        sand *= (0.74 + 0.26 * clamp(gravel / 0.25, 0., 2.3)) * (0.95 + 0.082 * micro + 0.018 * sandRipple);
        sand = mix(sand, beach * 1.34, 0.21 + shell * 0.25);
        n = normalize(n + float3(sandN.x, 0., -sandN.y) * 0.32);
        float wrack = smoothstep(0.57, 0.76, noise3(noise, p * float3(0.49, 1.0, 0.34))) * exp(-pow((p.y - 0.39) * 3.0, 2.));
        float specks = smoothstep(0.57, 0.79, noise3(noise, p * 23.)) * wrack;
        sand *= 1. - specks * 0.68;
        float reef = reefMask(noise, p) * (1. - smoothstep(-1.38, -0.18, p.y + dune * 0.27));
        float coral = fbm(noise, p * 3.7 + dune);
        float3 rubble = materialSample(maps.reef, p.xz * 0.22 + dune * 0.09, secondarySpan, 0.22).rgb;
        float submerged = 1. - smoothstep(-0.35, 0.02, p.y);
        albedo = mix(sand * (1. + 0.24*submerged), rubble * (0.57 + 0.70 * coral), reef);
        float dry = smoothstep(0.06, 0.36, p.y + 0.045*(dune-0.5));
        float damp = smoothstep(-0.20, 0.02, p.y) * (1.-dry);
        albedo *= mix(float3(1.),float3(1.46,1.43,1.40),dry);
        albedo *= mix(float3(1.),float3(0.77,0.72,0.61),damp);
        n = normalize(n + float3((dune - 0.5) * (0.16 + reef), 0, (coral - 0.5) * (0.15 + reef)));
    } else if (material == 11) {
        albedo = mix(float3(0.115,0.040,0.011), float3(0.46,0.24,0.067), tint);
        albedo *= 0.80 + 0.30*noise3(noise,p*18.);
    } else if (material == 12) {
        albedo = mix(float3(0.34,0.23,0.15), float3(0.84,0.77,0.62), tint);
    } else if (material == 10) {
        float weathering = fbm(noise, p * float3(9.,1.8,9.));
        float scars = abs(fract(tint*34. + weathering*0.34) - 0.5);
        float band = 1. - smoothstep(0.03, 0.13 + (secondary ? secondarySpan*2.5 : fwidth(tint)*14.), scars);
        albedo = mix(float3(0.12,0.102,0.074), float3(0.38,0.36,0.29), weathering);
        albedo *= 1. - band*0.26;
        albedo = mix(albedo, float3(0.16,0.19,0.068), smoothstep(0.80,1.,tint)*0.57);
    } else if (material == 4) {
        float3 fresh = mix(float3(0.18,0.30,0.048), float3(0.047,0.158,0.030), smoothstep(0.,0.68,tint));
        albedo = mix(fresh, float3(0.28,0.202,0.079), smoothstep(0.72,0.99,tint));
        leaves = 0.53 - 0.20*tint;
        roughness = 0.46;
    } else if (material == 3) {
        float grain = noise3(noise, p * float3(13., 2.4, 13.));
        albedo = mix(float3(0.10, 0.064, 0.034), float3(0.32, 0.26, 0.17), grain);
    } else {
        float fine = noise3(noise, p * 13.4), cluster = fbm(noise, p * 3.2);
        float leaf = smoothstep(0.46, 0.68, fine * 0.68 + cluster * 0.32);
        albedo = mix(float3(0.026, 0.060, 0.015), float3(0.138, 0.185, 0.044), tint);
        albedo = albedo * (0.58 + 0.95 * cluster) + leaf * float3(0.059, 0.076, 0.021);
        n = normalize(n + float3(fine - 0.5, cluster * 0.32, cluster - 0.5) * 0.82);
        leaves = 0.15;
    }
    if (leaves > 0. && dot(n, outgoing) < 0.) n = -n;
    float shadowLight = shadowAt(p, n, f, shadow);
    float ndl = max(0., dot(n, sun));
    float3 ambient = mix(float3(0.177, 0.180, 0.153), float3(0.37, 0.46, 0.54), saturate(n.y * 0.5 + 0.5));
    ambient += float3(0.006, 0.064, 0.055) * exp(-max(0., p.y) * 0.52) * (1. - max(0., n.y));
    if (f.daylight.z > 0.5) ambient = ambient * 0.10 + in.indirect.rgb;
    float through = max(0., -dot(n, sun)) * (0.74 + 0.26 * pow(saturate(dot(-sun, outgoing)), 3.));
    float3 direct = sunTint(sun.y) * (1.62 * ndl + leaves * (0.19 + 1.65*through) * float3(0.96,1.15,0.70)) * shadowLight;
    float cloudShadow = smoothstep(0.54, 0.74, noise3(noise, float3(p.xz * 0.017 + sun.xz * 3.2, f.weather.z)));
    direct *= (1. - cloudShadow * 0.23) * reliefSun;
    float3 light = albedo * (ambient * ao * (0.68 + 0.32 * shadowLight) + direct * (0.65 + ao * 0.35));
    if ((material == 1 || material == 2 || material == 9) && !chart) {
        float wet = 1. - smoothstep(0.14, 1.67, p.y);
        float3 halfVector = normalize(sun + outgoing);
        float spec = pow(saturate(dot(n, halfVector)), max(3., 2. / (roughness * roughness) - 2.));
        light += sunTint(sun.y) * spec * (0.026 + wet * 0.18) * shadowLight;
    }
    if (chart || secondary) return float4(light, p.y);
    float haze = 1. - exp(-max(0., distance - 30.) * 0.00195);
    light = mix(light, float3(0.26, 0.411, 0.51), haze);
    return float4(light, distance);
}
struct UVFrame { float3 tangent, bitangent; };
UVFrame textureFrame(float3 a, float3 b, float2 ua, float2 ub) {
    float sign = ua.x*ub.y - ua.y*ub.x < 0. ? -1. : 1.;
    float3 du = (a*ub.y - b*ua.y)*sign, dv = (b*ua.x - a*ub.x)*sign;
    return {du * rsqrt(max(1.e-18, dot(du,du))), dv * rsqrt(max(1.e-18, dot(dv,dv)))};
}
struct LandOutput { float4 radiance [[color(0)]]; uint mask [[sample_mask]]; };
fragment LandOutput landFragment(LandIn in [[stage_in]], constant Frame &f [[buffer(1)]],
                             texture3d<float> noise [[texture(0)]], depth2d<float> shadow [[texture(1)]],
                             texture2d<float> stone [[texture(5)]], texture2d<float> foliage [[texture(7)]],
                             texture2d<float> reefTile [[texture(8)]], texture2d<float> cliffN [[texture(10)]], texture2d<float> cliffARM [[texture(11)]],
                             texture2d<float> shore [[texture(12)]], texture2d<float> shoreN [[texture(13)]],
                             texture2d<float> sand [[texture(14)]], texture2d<float> sandN [[texture(15)]],
                             texture2d<float> tree [[texture(16)]], texture2d<float> treeN [[texture(17)]],
                             texture2d<float> outcrop [[texture(18)]], texture2d<float> outcropN [[texture(19)]],
                             texture2d<float> joints [[texture(22)]], texture2d<float> jointDetail [[texture(23)]],
                             texture2d<float> flutes [[texture(24)]]) {
    Materials maps = {stone, foliage, reefTile, cliffN, cliffARM, shore, shoreN, sand, sandN, tree, treeN, outcrop, outcropN, joints, jointDetail, flutes};
    float3 facet = normalize(cross(dfdx(in.world), dfdy(in.world)));
    float2 uv = float2(in.shade, in.material * 2.);
    UVFrame basis = textureFrame(dfdx(in.world), dfdy(in.world), dfdx(uv), dfdy(uv));
    float coverage = 1.;
    float4 color = surfaceRadiance(in, facet, f, noise, shadow, maps, 0., normalize(f.eyeTime.xyz - in.world), basis.tangent, basis.bitangent, coverage);
    uint samples = max(1u, uint(f.daylight.w));
    uint covered = uint(round(coverage * float(samples)));
    uint mask = samples == 1 ? 1u : (1u << covered) - 1u;
    if (covered > 0 && covered < samples && int(in.material) == 8) {
        uint slice = uint(in.shade*4.) + 4u*uint(fract(in.material)*18.);
        uint shift = hash32(slice) % samples;
        mask = ((mask << shift) | (mask >> (samples-shift))) & ((1u << samples)-1u);
    }
    return {color, mask};
}

constant uint waveSide = 256;
constant float waveExtent[3] = {35.0, 7.3, 1.61};

float2 waveVector(uint2 i, uint cascade) {
    int2 k = select(int2(i), int2(i) - int(waveSide), i >= waveSide/2);
    return float2(k) * (2.*pi / waveExtent[cascade]);
}
float2 gaussianWave(uint2 i, uint cascade, uint seed, float wind, float2 heading) {
    float2 k = waveVector(i, cascade);
    float k2 = dot(k,k);
    if (k2 == 0. || any(i == waveSide/2)) return 0.;
    float lengthK = sqrt(k2);
    float direction = dot(k/lengthK, heading);
    float lobe = (0.14 + 0.86 * direction*direction) * (direction < 0. ? 0.28 : 1.);
    float fetch = 1.8 + 1.35*wind, shortCut = 0.022;
    float band = cascade == 0 ? 1. - smoothstep(4., 9., lengthK)
               : (cascade == 1 ? smoothstep(4., 9., lengthK) * (1. - smoothstep(23.,46.,lengthK)) : smoothstep(23.,46.,lengthK));
    const float bandEnergy[3] = {1., 1.30, 1.85};
    float power = bandEnergy[cascade] * (0.000105 + 0.00012*wind*wind) * lobe * band * exp(-1./(k2*fetch*fetch) - k2*shortCut*shortCut) / (k2*k2);
    uint key = i.x + waveSide*(i.y + waveSide*cascade);
    float u = (float(hash32(key ^ seed) >> 8) + 0.5) / 16777216.;
    float theta = float(hash32(key + seed + 0x838169u) >> 8) * (2.*pi/16777216.);
    float amplitude = sqrt(-log(u)*power) * (2.*pi / waveExtent[cascade]);
    return float2(cos(theta), sin(theta)) * amplitude;
}
kernel void seedWaveSpectrum(constant uint &seed [[buffer(0)]], constant float &wind [[buffer(1)]],
                             device float4 *spectrum [[buffer(2)]], constant float2 &heading [[buffer(3)]], uint3 i [[thread_position_in_grid]]) {
    uint2 opposite = (waveSide - i.xy) & (waveSide-1);
    float2 a = gaussianWave(i.xy, i.z, seed, wind, heading), b = gaussianWave(opposite, i.z, seed, wind, heading);
    spectrum[i.x + waveSide*(i.y + waveSide*i.z)] = float4(a, b.x, -b.y);
}
float2 complexMultiply(float2 a, float2 b) { return float2(a.x*b.x-a.y*b.y, a.x*b.y+a.y*b.x); }

// Each threadgroup owns a complete row or column. A second complex transform carries the two real slope fields.
void inverseWaveFFT(threadgroup float4 *line, uint lane) {
    for (uint width = 2; width <= waveSide; width *= 2) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (lane < waveSide/2) {
            uint halfWidth = width/2, j = lane & (halfWidth-1);
            uint index = (lane / halfWidth) * width + j;
            float phi = (2.*pi/float(width)) * float(j);
            float2 w = float2(cos(phi), sin(phi));
            float4 first = line[index], second = line[index+halfWidth];
            second = float4(complexMultiply(w, second.xy), complexMultiply(w, second.zw));
            line[index] = first + second;
            line[index+halfWidth] = first - second;
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
}
kernel void transformWaveRows(constant float4 &time [[buffer(0)]], const device float4 *spectrum [[buffer(1)]],
                              device float4 *rows [[buffer(2)]], uint lane [[thread_index_in_threadgroup]],
                              uint3 group [[threadgroup_position_in_grid]]) {
    threadgroup float4 line[waveSide];
    uint index = lane + waveSide*(group.x + waveSide*group.y);
    float2 k = waveVector(uint2(lane, group.x), group.y);
    float waveNumber = length(k);
    float omega = sqrt(9.81*waveNumber + 0.000074*waveNumber*waveNumber*waveNumber);
    float liveRate = round(omega * 0.54 * (256./(2.*pi))) * (2.*pi/256.);
    float phase = liveRate * time.x;
    if (time.z > 0.) phase += round(liveRate * time.z / (2.*pi)) * (2.*pi / time.z) * time.y;
    float2 e = float2(cos(phase), sin(phase));
    float4 pair = spectrum[index];
    float2 h = complexMultiply(pair.xy, e) + complexMultiply(pair.zw, e*float2(1.,-1.));
    float2 slopes = float2(-k.x*h.y-k.y*h.x, k.x*h.x-k.y*h.y);
    line[reverse_bits(lane) >> 24] = float4(h, slopes);
    inverseWaveFFT(line, lane);
    rows[index] = line[lane];
}
kernel void transformWaveColumns(const device float4 *rows [[buffer(0)]], texture2d_array<float,access::write> surface [[texture(0)]],
                                 uint lane [[thread_index_in_threadgroup]], uint3 group [[threadgroup_position_in_grid]]) {
    threadgroup float4 line[waveSide];
    line[reverse_bits(lane) >> 24] = rows[group.x + waveSide*(lane + waveSide*group.y)];
    inverseWaveFFT(line, lane);
    float4 result = line[lane];
    surface.write(float4(result.x, result.z, result.w, 1.), uint2(group.x, lane), group.y);
}

float3 waveField(float2 p, float footprint, texture2d_array<float> spectrum, float3 exposure) {
    const float swellFloor[3] = {0.73, 0.43, 0.26};
    float3 field = 0.;
    for (uint i = 0; i < 3; ++i) {
        float lod = max(0., log2(max(1., footprint*float(waveSide)/waveExtent[i])));
        float3 wave = spectrum.sample(stoneSampler, p / waveExtent[i] + 0.5/float(waveSide), i, level(lod)).rgb;
        float sheltered = mix(swellFloor[i], 1., exposure.x);
        field += wave * sheltered;
        // Differentiate the height multiplied by its spatially varying wind exposure.
        field.yz += wave.x * (1. - swellFloor[i]) * exposure.yz;
    }
    return field;
}
float3 exposureAt(float2 p, constant Frame &f, texture2d<float> shelter) {
    return shelter.sample(imageSampler, (p - f.windDomain.xy) * f.windDomain.z + 0.5, level(0)).xyz;
}
// The determinant of the refracted wavefront maps a patch of sunlight onto a smaller or larger patch of sand.
float waveFocus(float3 bed, float depth, float footprint, constant Frame &f, texture3d<float> noise,
                texture2d_array<float> spectrum, texture2d<float> shelter, depth2d<float> shadow) {
    if (depth < 0.045 || depth > 8.) return 1.;
    float3 sunlight = refract(-f.sunClarity.xyz, float3(0,1,0), 1./1.333);
    float2 entry = bed.xz - sunlight.xz * depth / max(0.30, -sunlight.y);
    float delta = clamp(0.037 + depth*0.012 + footprint*0.33, 0.037, 0.22);
    float3 exposure = exposureAt(entry, f, shelter);
    float2 g = waveField(entry, delta, spectrum, exposure).yz;
    float2 gx = (waveField(entry + float2(delta,0.), delta, spectrum, exposure).yz - g) / delta;
    float2 gz = (waveField(entry + float2(0.,delta), delta, spectrum, exposure).yz - g) / delta;
    float travel = min(4.0, depth) * (0.28 + 0.14*(1.-f.sunClarity.y));
    float determinant = (1.-travel*gx.x) * (1.-travel*gz.y) - travel*travel*gx.y*gz.x;
    float concentration = clamp(1. / max(0.25, abs(determinant)), 0.52, 2.5);
    float2 phase = entry + g * (0.78 + depth * 0.24);
    float filament = causticWeb(noise, float3(phase.x,bed.y,phase.y), f.eyeTime.w);
    float light = 0.60 + 0.27 * concentration + 1.62 * filament * min(1.65, concentration);
    float sunlit = shadowAt(float3(entry.x,0.,entry.y), float3(0,1,0), f, shadow);
    return mix(1., light, sunlit*smoothstep(0.025,0.28,depth) * exp(-depth*0.25) / (1.+footprint*4.5));
}

float3 transmittedWater(float3 bed, float depth, float viewPath, float2 xz, float sunlit,
                        constant Frame &f, texture3d<float> noise) {
    float sediment = noise3(noise, float3(xz*0.043,3.7));
    float3 extinction = float3(0.34,0.082,0.054) * (0.89 + 0.27*sediment) / f.sunClarity.w;
    float sunTravel = depth * rsqrt(1. - dot(f.sunClarity.xz,f.sunClarity.xz)/(1.333*1.333));
    float3 viewTrans = exp(-extinction*viewPath);
    float3 volume = mix(float3(0.008,0.37,0.30), float3(0.004,0.105,0.183), smoothstep(1.9,12.,depth));
    return bed * exp(-extinction*(viewPath+sunTravel)) + volume*(1.-viewTrans)*(0.48+0.52*sunlit);
}

float waterFresnel(float3 ray, float3 normal, float fetch) {
    float cosI = saturate(dot(-ray,normal)), cosT = sqrt(1.-(1.-cosI*cosI)/(1.333*1.333));
    float rs = (cosI-1.333*cosT)/(cosI+1.333*cosT), rp = (1.333*cosI-cosT)/(1.333*cosI+cosT);
    float viewCos = max(0.001,-ray.y), roughness = 0.045+0.044*fetch;
    float masking = 2.*viewCos/(viewCos+sqrt(viewCos*viewCos+roughness*roughness*(1.-viewCos*viewCos)));
    return 0.5*(rs*rs+rp*rp)*masking;
}

float swashCoverage(float3 p, float depth, float time, texture3d<float> noise) {
    if (depth > 0.075) return 0.;
    float runup = noise3(noise,float3(p.xz*3.8,time*0.19));
    float d = depth - (0.006+0.024*runup);
    float lip = 1.-smoothstep(0.002,0.011,abs(d));
    float grain = noise3(noise,float3(p.xz*32.,time*0.34));
    float bubbles = 1.-smoothstep(0.018,0.12,abs(grain-0.48));
    float film = smoothstep(-0.004,0.009,d)*exp(-max(0.,d)*65.)*bubbles;
    return saturate(0.95*lip+0.97*film)*(0.55+0.45*smoothstep(0.17,0.67,grain));
}

// In very thin water the straight camera sample resolves individual grains better than the chart.
float contactBedWeight(float waterY, float landY) {
    return (1.-smoothstep(0.055,0.17,waterY-landY))*(1.-smoothstep(0.015,0.12,landY-waterY));
}

float3 displayColor(float3 linearColor) {
    float3 c = pow(max(0., linearColor), float3(1.055));
    float lum = max(0.001, dot(c, float3(0.2126,0.7152,0.0722)));
    float shoulder = min(lum, 0.63) + 0.41 * (1. - exp(-max(0., lum-0.63) / 0.41));
    c *= shoulder / lum;
    return saturate(mix(c, float3(shoulder), smoothstep(0.76, 1.8, lum) * 0.49));
}
float4 floorAt(float2 xz, texture2d<float> chart) {
    float2 uv = (xz + float2(0,10)) / 208.0 + 0.5;
    float boundary = max(abs(uv.x - 0.5), abs(uv.y - 0.5));
    return mix(chart.sample(imageSampler, uv), float4(0.12, 0.15, 0.12, -30.), smoothstep(0.47, 0.50, boundary));
}
float contactVisibility(float2 uv, float3 pos, float3 normal, constant Frame &f, texture2d<float> opaque) {
    const float2 offsets[] = {float2(0.42,0.13), float2(-0.26,0.43), float2(-0.55,-0.30), float2(0.30,-0.67),
                              float2(0.80,0.37), float2(-0.49,0.79), float2(-0.92,-0.42), float2(0.60,-0.79)};
    float2 radius = float2(float(opaque.get_height()) / float(opaque.get_width()), 1.) * 1.13 / max(3.0, length(pos));
    float occlusion = 0.;
    for (int i = 0; i < 8; ++i) {
        float2 q = uv + offsets[i] * radius;
        float d = opaque.sample(imageSampler, q).a;
        float3 delta = rayAt(q, f) * d - pos;
        float dist = max(0.015, length(delta));
        occlusion += max(0., dot(normal, delta / dist) - 0.13) * (1. - smoothstep(0.29, 2.5, dist));
    }
    return max(0.54, 1. - occlusion * 0.12);
}
struct WaterSurface { bool water; float3 dry, ray, p, n; float distance, footprint, fetch; };
WaterSurface visibleSurface(float2 uv, constant Frame &f, texture2d_array<float> spectrum, texture2d<float> shelter, texture2d<float> opaque) {
    float3 ray = rayAt(uv, f), eye = f.eyeTime.xyz;
    float4 dry = opaque.sample(imageSampler, uv);
    float plane = min(4090., eye.y / max(0.00001, -ray.y));
    float3 p = eye + ray * plane;
    float footprint = max(length(dfdx(p)), length(dfdy(p)));
    float3 relative = ray * dry.a;
    float3 geometricNormal = normalize(cross(dfdx(relative), dfdy(relative)));
    if (dot(geometricNormal, ray) > 0.) geometricNormal = -geometricNormal;
    if (ray.y >= -0.00006 || plane > dry.a + 1.4) {
        if (dry.a < 140.) dry.rgb *= contactVisibility(uv, relative, geometricNormal, f, opaque);
        return {false, dry.rgb, ray, p, float3(0,1,0), plane, footprint, 0.};
    }
    float3 wave = waveField(p.xz, footprint, spectrum, exposureAt(p.xz, f, shelter));
    float distance = min(4090., (eye.y - wave.x) / max(0.00001, -ray.y));
    if (distance >= dry.a) return {false, dry.rgb, ray, p, float3(0,1,0), plane, footprint, 0.};
    p = eye + ray * distance;
    float fetch = smoothstep(19., 125., distance);
    float3 n = normalize(float3(-wave.y, 1., -wave.z));
    return {true, dry.rgb, ray, p, n, distance, footprint, fetch};
}
fragment float4 oceanFragment(ScreenIn in [[stage_in]], constant Frame &f [[buffer(1)]],
                              texture3d<float> noise [[texture(0)]], depth2d<float> shadow [[texture(1)]],
                              texture2d<float> opaque [[texture(3)]], texture2d<float> mirror [[texture(4)]],
                              texture2d<float> chart [[texture(6)]], texture2d<float> reefTile [[texture(8)]],
                              texture2d<float> daylight [[texture(9)]], texture2d_array<float> spectrum [[texture(20)]], texture2d<float> shelter [[texture(21)]]) {
    float2 uv = in.uv;
    WaterSurface s = visibleSurface(uv, f, spectrum, shelter, opaque);
    if (!s.water) return float4(displayColor(s.dry), 1.);
    float3 ray = s.ray, p = s.p, n = s.n, sun = f.sunClarity.xyz;
    float distance = s.distance, footprint = s.footprint, fetch = s.fetch;
    float3 below = refract(ray, n, 1.0 / 1.333);
    float travel = 0., previousTravel = 0.;
    float3 bedPoint = p;
    float4 bed = floorAt(bedPoint.xz, chart);
    // Advance to the first submerged surface. A depth discontinuity at a ledge brackets the hit.
    for (int i = 0; i < 8; ++i) {
        float gap = bedPoint.y - bed.a;
        if (gap <= 0.025) break;
        previousTravel = travel;
        travel = min(58., travel + max(0.14, gap*0.79/max(0.25,-below.y)));
        bedPoint = p + below*travel;
        bed = floorAt(bedPoint.xz,chart);
    }
    if (bedPoint.y < bed.a-0.055) {
        for (int i = 0; i < 4; ++i) {
            float t = 0.5*(previousTravel+travel);
            float3 pos = p + below*t;
            if (pos.y > floorAt(pos.xz,chart).a) previousTravel = t;
            else travel = t;
        }
        bedPoint = p + below*travel;
        bed = floorAt(bedPoint.xz,chart);
    }
    float4 straight = opaque.sample(imageSampler,uv);
    float3 straightPoint = f.eyeTime.xyz + ray*straight.a;
    if (straightPoint.y >= p.y-0.17 && straightPoint.y <= p.y+0.12 && straight.a < 1000.) {
        float contact = contactBedWeight(p.y,straightPoint.y);
        bed = mix(bed,float4(straight.rgb,straightPoint.y),contact);
        bedPoint = mix(bedPoint,straightPoint,contact);
    }
    float depth = max(0., p.y - bed.a);
    float3 floorPos = float3(bedPoint.x, bed.a, bedPoint.z);
    float reef = reefMask(noise, floorPos) * smoothstep(0.68, 1.55, depth);
    float3 grit = reefTile.sample(stoneSampler, bedPoint.xz * 0.43 + f.weather.z * 0.13).rgb;
    bed.rgb *= mix(float3(1.), clamp((grit + 0.055) / float3(0.26, 0.24, 0.18), 0.30, 2.45), reef * 0.72);
    float sunlit = shadowAt(p, float3(0,1,0), f, shadow);
    bed.rgb *= waveFocus(floorPos,depth,footprint,f,noise,spectrum,shelter,shadow);
    float3 water = transmittedWater(bed.rgb,depth,depth/max(0.29,-below.y),p.xz,sunlit,f,noise);
    float fresnel = waterFresnel(ray,n,fetch);
    // Project the disturbed reflection back into the mirrored camera at the sampled object's range.
    // Rock at the waterline moves little. A distant tower or sky has a longer reflected path.
    float reach = clamp(mirror.sample(imageSampler,uv).a-distance, 0., 550.);
    float3 above = reflect(ray,n);
    above.y = max(0.002,abs(above.y));
    float3 reflectedPoint = p + above*reach;
    float4 clip = f.vp * float4(reflectedPoint.x,-reflectedPoint.y,reflectedPoint.z,1.);
    float2 reflectedUV = float2(0.5,-0.5)*clip.xy/max(0.01,clip.w) + 0.5;
    float3 reflection = mirror.sample(imageSampler, reflectedUV).rgb;
    float2 edge = abs(reflectedUV - 0.5);
    float offscreen = smoothstep(0.49,0.51,max(edge.x,edge.y));
    float unresolved = smoothstep(0.065,0.60,footprint)*fetch;
    float3 sky = skyRadiance(normalize(above + float3(0,unresolved*0.42,0)),sun,f.daylight.xy,daylight,1.+5.*unresolved);
    reflection = mix(reflection,sky,max(offscreen,unresolved*0.53));
    float3 halfway = normalize(sun - ray);
    float nh = saturate(dot(n, halfway));
    float glint = (pow(nh, 1200.) * 2.65 + pow(nh, 140.) * 0.07) * sunlit;
    float3 color = mix(water, reflection, fresnel) + sunTint(sun.y) * glint;
    float swash = swashCoverage(p,depth,f.eyeTime.w,noise);
    if (swash > 0.) {
        float dx = max(0.13, 208./float(chart.get_width()));
        float2 gradient = float2(floorAt(bedPoint.xz+float2(dx,0),chart).a,
                                 floorAt(bedPoint.xz+float2(0,dx),chart).a) - bed.a;
        swash *= 1. - smoothstep(0.19,0.63,length(gradient)/dx);
    }
    color = mix(color, float3(0.94,0.96,0.93), swash*0.77);
    float haze = 1. - exp(-max(0., distance - 48.) * 0.00165);
    float3 horizon = skyRadiance(normalize(float3(ray.x, 0.002, ray.z)), sun, f.daylight.xy, daylight, 5.);
    color = mix(color, horizon * 0.89, haze);
    return float4(displayColor(color), 1.);
}

struct CoastHit { float distance; uint primitive; float3 weights; bool found; };

CoastHit traceCoast(float3 origin, float3 direction, float limit, primitive_acceleration_structure geometry,
                    const device Vertex *vertices, const device uint *indices, texture2d<float> foliage, texture2d<float> tree, float lod) {
    intersector<triangle_data> query;
    query.assume_geometry_type(geometry_type::triangle);
    ray r(origin, direction, 0.025, limit);
    for (int layer = 0; layer < 10; ++layer) {
        auto hit = query.intersect(r, geometry);
        if (hit.type == intersection_type::none) break;
        float2 bc = hit.triangle_barycentric_coord;
        float3 w = float3(1. - bc.x - bc.y, bc.x, bc.y);
        uint base = hit.primitive_id * 3;
        Vertex a = vertices[indices[base]];
        int tag = int(a.positionMaterial.w + 0.001);
        if (tag == 5 || tag == 8) {
            Vertex b = vertices[indices[base+1]], c = vertices[indices[base+2]];
            float u = dot(w, float3(a.normalShade.w, b.normalShade.w, c.normalShade.w));
            float v = (dot(w, float3(a.positionMaterial.w, b.positionMaterial.w, c.positionMaterial.w)) - float(tag)) * 2.;
            float alpha = tag == 5 ? foliage.sample(stoneSampler, float2(u,v), level(lod)).a
                                   : tree.sample(stoneSampler, float2(u,v), level(max(0., lod-2.))).a;
            if (tag == 8) alpha *= treeSliceVisibility(v,normalize(a.normalShade.xz),-direction);
            if (alpha < (tag == 5 ? 0.32 : 0.37)) {
                r.min_distance = hit.distance + 0.006;
                if (r.min_distance < limit) continue;
                break;
            }
        }
        return {hit.distance, hit.primitive_id, w, true};
    }
    return {limit, 0, float3(0.), false};
}

kernel void bakeIrradiance(const device Vertex *vertices [[buffer(0)]], const device uint *indices [[buffer(1)]],
                           device half4 *irradiance [[buffer(2)]], primitive_acceleration_structure geometry [[buffer(3)]],
                           constant uint &count [[buffer(4)]], constant float4 &sun [[buffer(5)]],
                           constant float2 &skySun [[buffer(6)]], texture2d<float> leaves [[texture(0)]],
                           texture2d<float> sky [[texture(1)]], texture2d<float> tree [[texture(2)]], uint id [[thread_position_in_grid]]) {
    if (id >= count) return;
    Vertex v = vertices[id];
    float3 p = v.positionMaterial.xyz, n = normalize(v.normalShade.xyz);
    float3 tangent = normalize(cross(n, abs(n.y) > 0.93 ? float3(1,0,0) : float3(0,1,0)));
    float3 bitangent = cross(n, tangent), bounce = 0.;
    float visibility = 0.;
    int samples = (int(v.positionMaterial.w) == 5 || int(v.positionMaterial.w) == 8) ? 8 : 22;
    float rotation = float(hash32(id * 1319u) >> 8) * (2. * pi / 16777216.);
    for (int i = 0; i < samples; ++i) {
        float u = (float(i) + 0.5) / float(samples), a = rotation + float(i) * 2.39996323;
        float3 dir = (cos(a) * tangent + sin(a) * bitangent) * sqrt(u) + n * sqrt(1. - u);
        CoastHit hit = traceCoast(p + n * 0.066, dir, 46., geometry, vertices, indices, leaves, tree, 3.);
        if (!hit.found) {
            visibility += 1.;
            float3 environment = dir.y > 0. ? skyRadiance(dir, sun.xyz, skySun, sky, 4.) : float3(0.018,0.19,0.17);
            bounce += min(environment, float3(1.9)) * 0.64;
            continue;
        }
        uint base = hit.primitive * 3;
        Vertex va = vertices[indices[base]], vb = vertices[indices[base+1]], vc = vertices[indices[base+2]];
        float3 hn = normalize(va.normalShade.xyz*hit.weights.x + vb.normalShade.xyz*hit.weights.y + vc.normalShade.xyz*hit.weights.z);
        float3 hp = p + n * 0.066 + dir * hit.distance;
        if (dot(hn, dir) > 0.) hn = -hn;
        int m = int(va.positionMaterial.w + 0.001);
        float3 albedo = m == 0 || m == 12 ? float3(0.68,0.53,0.36)
                      : (m == 1 || m == 9 ? float3(0.37,0.35,0.32)
                      : (m == 11 ? float3(0.29,0.14,0.04) : float3(0.075,0.12,0.046)));
        if (hp.y < 0.) albedo *= float3(0.20,0.74,0.84);
        float lambert = max(0., dot(hn, sun.xyz));
        if (lambert > 0.04) {
            CoastHit blocker = traceCoast(hp + hn * 0.065, sun.xyz, 67., geometry, vertices, indices, leaves, tree, 4.);
            if (blocker.found) lambert *= 0.12;
        }
        bounce += albedo * (0.15 + lambert * 1.22) * (0.67 + 0.33 * exp(-hit.distance * 0.13));
    }
    irradiance[id] = half4(float4(bounce / float(samples), visibility / float(samples)));
}

float3 hitRadiance(CoastHit hit, constant Frame &f, const device Vertex *vertices, const device uint *indices,
                   const device half4 *indirect, texture3d<float> noise, depth2d<float> shadow, Materials maps, float3 outgoing, float pixelSpan, thread float3 &position) {
    uint base = hit.primitive * 3;
    uint3 ix = uint3(indices[base], indices[base+1], indices[base+2]);
    Vertex a = vertices[ix.x], b = vertices[ix.y], c = vertices[ix.z];
    float3 w = hit.weights;
    float4 p = a.positionMaterial*w.x + b.positionMaterial*w.y + c.positionMaterial*w.z;
    float4 n = a.normalShade*w.x + b.normalShade*w.y + c.normalShade*w.z;
    position = p.xyz;
    float3 facet = normalize(cross(b.positionMaterial.xyz-a.positionMaterial.xyz, c.positionMaterial.xyz-a.positionMaterial.xyz));
    float4 gi = float4(indirect[ix.x])*w.x + float4(indirect[ix.y])*w.y + float4(indirect[ix.z])*w.z;
    LandIn sample = {float4(0.), p.xyz, normalize(n.xyz), n.w, p.w, gi};
    float2 uvA = float2(a.normalShade.w, a.positionMaterial.w * 2.);
    float2 uvB = float2(b.normalShade.w, b.positionMaterial.w * 2.);
    float2 uvC = float2(c.normalShade.w, c.positionMaterial.w * 2.);
    UVFrame basis = textureFrame(b.positionMaterial.xyz-a.positionMaterial.xyz, c.positionMaterial.xyz-a.positionMaterial.xyz, uvB-uvA, uvC-uvA);
    float coverage = 1.;
    return surfaceRadiance(sample, facet, f, noise, shadow, maps, max(0.003, pixelSpan), outgoing, basis.tangent, basis.bitangent, coverage).rgb;
}

fragment float4 tracedWaterFragment(ScreenIn in [[stage_in]], constant Frame &f [[buffer(1)]],
                                    primitive_acceleration_structure geometry [[buffer(3)]],
                                    const device Vertex *vertices [[buffer(4)]], const device uint *indices [[buffer(5)]],
                                    const device half4 *irradiance [[buffer(6)]], texture3d<float> noise [[texture(0)]],
                                    depth2d<float> shadow [[texture(1)]], texture2d<float> clouds [[texture(2)]],
                                    texture2d<float> opaque [[texture(3)]], texture2d<float> stone [[texture(5)]],
                                    texture2d<float> leaves [[texture(7)]], texture2d<float> reef [[texture(8)]],
                                    texture2d<float> daylight [[texture(9)]], texture2d<float> cliffN [[texture(10)]], texture2d<float> cliffARM [[texture(11)]],
                             texture2d<float> shore [[texture(12)]], texture2d<float> shoreN [[texture(13)]],
                             texture2d<float> sand [[texture(14)]], texture2d<float> sandN [[texture(15)]],
                             texture2d<float> tree [[texture(16)]], texture2d<float> treeN [[texture(17)]],
                             texture2d<float> outcrop [[texture(18)]], texture2d<float> outcropN [[texture(19)]],
                             texture2d<float> joints [[texture(22)]], texture2d<float> jointDetail [[texture(23)]], texture2d<float> flutes [[texture(24)]],
                             texture2d_array<float> spectrum [[texture(20)]], texture2d<float> shelter [[texture(21)]]) {
    Materials maps = {stone, leaves, reef, cliffN, cliffARM, shore, shoreN, sand, sandN, tree, treeN, outcrop, outcropN, joints, jointDetail, flutes};
    WaterSurface s = visibleSurface(in.uv, f, spectrum, shelter, opaque);
    if (!s.water) return float4(displayColor(s.dry), 1.);
    float3 sun = f.sunClarity.xyz, below = refract(s.ray, s.n, 1. / 1.333);
    float3 above = reflect(s.ray, s.n);
    // The neighbouring wave masks normals that would reflect the seabed at grazing incidence.
    above.y = max(0.004, abs(above.y));
    above = normalize(above);
    float lod = clamp(log2(1. + s.footprint * 100.), 0., 7.);
    CoastHit floorHit = traceCoast(s.p + below * 0.018, below, 68., geometry, vertices, indices, leaves, tree, lod);
    float3 bedPoint = s.p + below * floorHit.distance;
    float3 bed = 0.;
    float waterPath = floorHit.distance;
    if (floorHit.found) bed = hitRadiance(floorHit, f, vertices, indices, irradiance, noise, shadow, maps, -below,
                                         s.footprint * (1.0 + min(2.0, waterPath*0.19)), bedPoint);
    float4 straight = opaque.sample(imageSampler, in.uv);
    float3 straightPoint = f.eyeTime.xyz + s.ray * straight.a;
    if (straightPoint.y >= s.p.y - 0.17 && straightPoint.y <= s.p.y + 0.12 && straight.a < 1000.) {
        float contact = contactBedWeight(s.p.y,straightPoint.y);
        bedPoint = mix(bedPoint,straightPoint,contact);
        waterPath = mix(waterPath,max(0.,s.p.y-straightPoint.y)/max(0.35,-below.y),contact);
        bed = mix(bed,straight.rgb,contact);
    }
    float depth = max(0., s.p.y - bedPoint.y);
    float sunVis = shadowAt(s.p, float3(0,1,0), f, shadow);
    bed *= waveFocus(bedPoint,depth,s.footprint,f,noise,spectrum,shelter,shadow);
    float3 reflection;
    float3 reflectedPoint = s.p;
    CoastHit reflected = traceCoast(s.p + above * 0.025, above, 780., geometry, vertices, indices, leaves, tree, lod);
    if (reflected.found) {
        reflection = hitRadiance(reflected, f, vertices, indices, irradiance, noise, shadow, maps, -above,
                                 s.footprint + reflected.distance * 0.003, reflectedPoint);
        reflection = mix(reflection, float3(0.26,0.411,0.51), 1. - exp(-max(0., reflected.distance-16.) * 0.00275));
    } else {
        reflection = atmosphere(above, f, clouds, daylight, 1. + 3.4 * s.fetch);
    }
    float3 transmitted = transmittedWater(bed,depth,waterPath,s.p.xz,sunVis,f,noise);
    float fresnel = waterFresnel(s.ray,s.n,s.fetch);
    // Pixel filtering removes high-frequency slopes in the distance. Integrate their broad sky
    // lobe as the single resolved reflection becomes narrower than the pixel footprint.
    float unresolved = smoothstep(0.065, 0.60, s.footprint) * smoothstep(28., 108., s.distance);
    float3 meanSky = skyRadiance(normalize(above + float3(0.,0.42,0.)), sun, f.daylight.xy, daylight, 6.);
    reflection = mix(reflection, meanSky * 0.72, unresolved * 0.65);
    float3 color = mix(transmitted, reflection, fresnel);
    float nh = saturate(dot(s.n, normalize(sun-s.ray)));
    float sunGlint = 3.2 * pow(nh, 1500.) + 0.08 * pow(nh, 160.);
    color += sunTint(sun.y) * sunVis * sunGlint;
    if (depth < 0.095 && floorHit.found && int(vertices[indices[floorHit.primitive*3]].positionMaterial.w) == 0) {
        color = mix(color, float3(0.94,0.96,0.93), swashCoverage(s.p,depth,f.eyeTime.w,noise)*0.77);
    }
    float3 horizon = skyRadiance(normalize(float3(s.ray.x, 0.002, s.ray.z)), sun, f.daylight.xy, daylight, 5.);
    color = mix(color, horizon * 0.89, 1.-exp(-max(0., s.distance-55.)*0.00185));
    return float4(displayColor(color), 1.);
}
