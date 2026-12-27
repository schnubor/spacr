// The example disk: orange slabs come out and go back in, dark ones stay.
const headline = document.querySelector("h1");
const free = document.querySelector("#free");
const note = document.querySelector("#note");
const removable = [...document.querySelectorAll(".out-ok")];
const alreadyFree = Number(free.textContent);
const total = sum(removable);

function sum(slabs) {
  return slabs.reduce((gb, slab) => gb + Number(slab.dataset.gb), 0);
}

function update() {
  const freed = sum(removable.filter((slab) => slab.ariaPressed === "true"));
  free.textContent = alreadyFree + freed;
  headline.style.setProperty("--freed", freed / total);
  return freed;
}

for (const slab of removable) {
  slab.addEventListener("click", () => {
    clearTimeout(demo);
    slab.ariaPressed = String(slab.ariaPressed !== "true");
    const freed = update();
    note.textContent =
      freed === total ? "That’s everything that can go. The rest is yours."
      : freed > 0 ? `${freed} GB back. Click a block again to put it back.`
      : "An example disk. Pull out the orange blocks.";
  });
}

for (const slab of document.querySelectorAll(".slab:not(.out-ok)")) {
  slab.addEventListener("click", () => {
    clearTimeout(demo);
    note.textContent = slab.dataset.why;
    slab.classList.add("stuck");
  });
  slab.addEventListener("animationend", () => slab.classList.remove("stuck"));
}

// Pull one out on load to show what the orange ones do.
const demo = setTimeout(() => {
  document.querySelector("[data-first]").ariaPressed = "true";
  update();
}, 700);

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
