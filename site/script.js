import { TextMorph } from "./torph.js";

// The example disk: orange slabs come out and go back in, dark ones stay.
const headline = document.querySelector("h1");
const alreadyFree = Number(document.querySelector("#free").textContent);
const free = morphing("#free");
const note = morphing("#note span");
const removable = [...document.querySelectorAll(".out-ok")];
const total = sum(removable);

// Text that morphs from one value to the next, starting with what the page says.
function morphing(selector) {
  const element = document.querySelector(selector);
  const morph = new TextMorph({ element, duration: 600 });
  morph.update(element.textContent);
  return morph;
}

function sum(slabs) {
  return slabs.reduce((gb, slab) => gb + Number(slab.dataset.gb), 0);
}

function update() {
  const freed = sum(removable.filter((slab) => slab.ariaPressed === "true"));
  free.update(String(alreadyFree + freed));
  headline.style.setProperty("--freed", freed / total);
  return freed;
}

for (const slab of removable) {
  slab.addEventListener("click", () => {
    clearTimeout(demo);
    slab.ariaPressed = String(slab.ariaPressed !== "true");
    const freed = update();
    note.update(
      freed === total ? "That’s everything that can go. The rest is yours."
      : freed > 0 ? `${freed} GB back. Click a block again to put it back.`
      : "An example disk. Pull out the orange blocks.");
  });
}

for (const slab of document.querySelectorAll(".slab:not(.out-ok)")) {
  slab.addEventListener("click", () => {
    clearTimeout(demo);
    note.update(slab.dataset.why);
    slab.classList.add("stuck");
  });
  slab.addEventListener("animationend", () => slab.classList.remove("stuck"));
}

// Pull one out on load to show what the orange ones do.
const demo = setTimeout(() => {
  document.querySelector("[data-first]").ariaPressed = "true";
  update();
}, 700);

// On a narrow screen the screenshots scroll sideways, so the keyboard has to reach them.
const narrow = matchMedia("(max-width: 760px)");
function makeScreensReachable() {
  for (const screen of document.querySelectorAll("picture")) {
    if (narrow.matches) screen.tabIndex = 0;
    else screen.removeAttribute("tabindex");
  }
}
narrow.addEventListener("change", makeScreensReachable);
makeScreensReachable();

// A phone can't use the download, so it passes the link on instead.
if (matchMedia("(hover: none) and (pointer: coarse)").matches && (navigator.share || navigator.clipboard)) {
  const send = document.querySelector("#send");
  const url = document.querySelector("link[rel=canonical]").href;
  document.querySelector("#download").hidden = true;
  send.hidden = false;
  send.addEventListener("click", async () => {
    if (navigator.share) {
      // Rejects when the share sheet is closed, which is fine.
      navigator.share({ title: "Spacr", url }).catch(() => {});
      return;
    }
    await navigator.clipboard.writeText(url);
    send.textContent = "Link copied";
    setTimeout(() => { send.textContent = "Send link to your Mac"; }, 2000);
  });
}

const copy = document.querySelector("#copy");
if (navigator.clipboard) {
  copy.hidden = false;
  copy.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(document.querySelector("#command").textContent);
      copy.textContent = "Copied";
    } catch {
      copy.textContent = "Couldn’t copy";
    }
    setTimeout(() => { copy.textContent = "Copy"; }, 2000);
  });
}
