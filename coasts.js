const scenes = [
  ["karst-lagoon", "Karst lagoon", "Sunlit limestone towers rising from a clear lagoon beside a sandy beach."],
  ["archipelago", "Archipelago", "An elevated view across turquoise reef shelves and tree-topped islands."],
  ["cove-panorama", "Palm-lined cove", "A sweep of sand framed by palms and a freestanding limestone stack."]
];
const picture = document.querySelector("#coast-image");
const label = document.querySelector("#coast-name");
let current = 0;
function selectScene(step) {
  current = (current + step + scenes.length) % scenes.length;
  const [file, name, description] = scenes[current];
  picture.src = `assets/${file}.webp`;
  picture.alt = description;
  label.textContent = name;
}
document.querySelector("#prev").addEventListener("click", () => selectScene(-1));
document.querySelector("#next").addEventListener("click", () => selectScene(1));
document.querySelector(".arrows").hidden = false;
