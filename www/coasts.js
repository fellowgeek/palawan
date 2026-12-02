const scenes = [
  ["karst-lagoon", "Karst lagoon", "Sunlit limestone towers rising from a clear lagoon beside a sandy beach."],
  ["archipelago", "Archipelago", "An elevated view across turquoise reef shelves and tree-topped islands."],
  ["cove-panorama", "Palm-lined cove", "A sweep of sand framed by palms and a freestanding limestone stack."],
  ["reef-channel", "Reef channel", "Blue water opens between islands above a shallow reef."],
  ["beach-cove", "Beach cove", "Clear water follows a curving beach below a limestone tower."],
  ["limestone-passage", "Limestone passage", "Steep rock faces enclose a narrow passage of rippled water."]
];

const hero = document.querySelector(".hero");
const label = document.querySelector("#coast-name");
const playback = document.querySelector("#playback");
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
let picture = document.querySelector("#coast-image");
let selected = 0;
let displayed = 0;
let request = 0;
let playing = !reducedMotion.matches;
let visible = true;
let timer;

function schedule() {
  clearTimeout(timer);
  const active = playing && visible && !document.hidden;
  hero.toggleAttribute("data-paused", !active);
  label.setAttribute("aria-live", playing ? "off" : "polite");
  playback.textContent = playing ? "Ⅱ" : "▷";
  playback.setAttribute("aria-label", playing ? "Pause slideshow" : "Play slideshow");
  if (active) timer = setTimeout(() => selectScene(1), 8000);
}

async function selectScene(step) {
  clearTimeout(timer);
  const ticket = ++request;
  selected = (selected + step + scenes.length) % scenes.length;
  const [file, name, description] = scenes[selected];
  const incoming = new Image();
  const base = `assets/coasts/${file}-`;
  incoming.alt = description;
  incoming.sizes = picture.sizes;
  incoming.srcset = [1600, 2560, 3840].map(width => `${base}${width}.webp ${width}w`).join(", ");
  incoming.src = base + "1600.webp";
  try {
    await incoming.decode();
  } catch {
    if (ticket === request) {
      selected = displayed;
      schedule();
    }
    return;
  }
  if (ticket !== request) return;

  const outgoing = picture;
  outgoing.removeAttribute("id");
  outgoing.alt = "";
  incoming.id = "coast-image";
  incoming.className = "scenery drifting arriving";
  outgoing.after(incoming);
  picture = incoming;
  displayed = selected;
  label.textContent = name;
  setTimeout(() => outgoing.remove(), reducedMotion.matches ? 0 : 1350);
  schedule();
}

playback.addEventListener("click", () => {
  playing = !playing;
  request++;
  selected = displayed;
  schedule();
});
document.querySelector("#prev").addEventListener("click", () => selectScene(-1));
document.querySelector("#next").addEventListener("click", () => selectScene(1));
document.addEventListener("visibilitychange", schedule);
new IntersectionObserver(([entry]) => {
  visible = entry.isIntersecting;
  schedule();
}).observe(hero);
reducedMotion.addEventListener("change", () => {
  playing = !reducedMotion.matches;
  schedule();
});
picture.classList.add("drifting");
document.querySelector(".arrows").hidden = false;
schedule();
