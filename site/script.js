import { TextMorph } from "./torph.js";

const narrow = matchMedia("(max-width: 760px)");
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");

// Text that morphs from one value to the next, starting with what the page says.
function morphing(selector) {
  const element = document.querySelector(selector);
  const morph = new TextMorph({ element, duration: 600 });
  morph.update(element.textContent);
  return morph;
}

// A button label that says something else for a moment.
function label(selector) {
  const text = document.querySelector(selector).textContent;
  const morph = morphing(selector);
  let timer;
  return (message) => {
    clearTimeout(timer);
    morph.update(message);
    timer = setTimeout(() => morph.update(text), 2500);
  };
}

// The example disk: orange slabs come out and go back in, dark ones stay.
const headline = document.querySelector("h1");
const alreadyFree = Number(document.querySelector("#free").textContent);
const free = morphing("#free");
const note = morphing("#note span");
const removable = [...document.querySelectorAll(".out-ok")];
const total = sum(removable);

function sum(slabs) {
  return slabs.reduce((gb, slab) => gb + Number(slab.dataset.gb), 0);
}

const isOut = (slab) => slab.ariaPressed === "true";

function stretchHeadline(freed) {
  headline.style.setProperty("--freed", freed / total);
}

function update() {
  const freed = sum(removable.filter(isOut));
  free.update(String(alreadyFree + freed));
  stretchHeadline(freed);
  return freed;
}

function toggle(slab) {
  slab.ariaPressed = String(!isOut(slab));
  const freed = update();
  note.update(
    freed === total ? "That’s everything that can go. The rest is yours."
    : freed > 0 ? `${freed} GB back. Push a block back in to keep it.`
    : "An example disk. Pull out the orange blocks.");
}

for (const slab of document.querySelectorAll(".slab")) {
  const canGo = removable.includes(slab);
  let pull = null;
  let wasPulled = false;

  slab.addEventListener("click", (event) => {
    // Letting go of a slab also counts as a click. Keys have no detail.
    if (wasPulled && event.detail) return;
    clearTimeout(demo);
    if (canGo) return toggle(slab);
    note.update(slab.dataset.why);
    slab.classList.add("stuck");
  });
  slab.addEventListener("animationend", () => slab.classList.remove("stuck"));

  slab.addEventListener("pointerdown", (event) => {
    wasPulled = false;
    // Where slabs come out upwards, a finger moving up has to scroll the page.
    if (event.button !== 0 || (event.pointerType === "touch" && !narrow.matches)) return;
    // Picks the slab up where it is, even halfway through moving.
    const now = new DOMMatrix(getComputedStyle(slab).transform);
    pull = {
      start: pointer(event),
      from: narrow.matches ? now.m41 : -now.m42,
      reach: canGo ? reach(slab) : 0,
      others: sum(removable.filter((other) => other !== slab && isOut(other))),
      last: pointer(event), time: event.timeStamp, speed: 0, at: 0,
    };
  });

  slab.addEventListener("pointermove", (event) => {
    if (!pull) return;
    const here = pointer(event);
    if (!wasPulled) {
      if (Math.abs(here - pull.start) < 4) return;
      wasPulled = true;
      clearTimeout(demo);
      slab.setPointerCapture(event.pointerId);
      slab.classList.add("held");
    }
    const elapsed = event.timeStamp - pull.time;
    if (elapsed > 0) pull.speed = (here - pull.last) / elapsed;
    pull.last = here;
    pull.time = event.timeStamp;
    pull.at = pull.from + here - pull.start;
    const shown = withGive(pull.at, pull.reach);
    slab.style.transform = narrow.matches ? `translateX(${shown}px)` : `translateY(${-shown}px)`;
    if (canGo) stretchHeadline(pull.others + slab.dataset.gb * Math.min(1, Math.max(0, pull.at / pull.reach)));
  });

  function letGo(event) {
    if (!pull) return;
    // A pause before letting go means it was put there, not thrown.
    const speed = event.timeStamp - pull.time < 80 ? pull.speed : 0;
    const { at, reach } = pull;
    pull = null;
    if (!wasPulled) return;
    slab.classList.remove("held");
    slab.style.transform = "";
    if (event.type === "pointercancel") return void update();
    if (!canGo) return note.update(slab.dataset.why);
    const comesOut = Math.abs(speed) > .4 ? speed > 0 : at > reach / 2;
    if (comesOut === isOut(slab)) update();
    else toggle(slab);
  }
  slab.addEventListener("pointerup", letGo);
  slab.addEventListener("pointercancel", letGo);
}

// How far along the pointer is in the direction slabs come out: right on a phone, otherwise up.
function pointer(event) {
  return narrow.matches ? event.clientX : -event.clientY;
}

// How far a slab comes out, from --out in style.css.
function reach(slab) {
  const [x, y] = getComputedStyle(slab).getPropertyValue("--out").split(",").map(parseFloat);
  return narrow.matches ? x / 100 * slab.offsetWidth : -y * parseFloat(getComputedStyle(document.documentElement).fontSize);
}

// Past either end a slab follows less and less, and never more than 14 pixels.
function withGive(at, reach) {
  const end = Math.min(reach, Math.max(0, at));
  const over = at - end;
  return end + Math.sign(over) * 14 * (1 - Math.exp(-Math.abs(over) / 60));
}

// Pull one out on load to show what the orange ones do.
const demo = setTimeout(() => {
  document.querySelector("[data-first]").ariaPressed = "true";
  update();
}, 700);

// The Mac blocks Spacr once, so point at the steps for that as soon as they matter.
const sayOnDownload = label("#download span");
document.querySelector("#download").addEventListener("click", () => {
  sayOnDownload("Downloading…");
  const steps = document.querySelector(".first-open");
  steps.scrollIntoView({ block: "nearest" });
  if (reducedMotion.matches) return;
  steps.animate({ transform: ["none", "translateY(-.75rem)", "none"] }, { duration: 700, delay: 150, easing: "ease-in-out" });
});

// On a narrow screen the screenshots scroll sideways, so the keyboard has to reach them.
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
  const say = label("#send span");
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
    say("Link copied");
  });
}

const copy = document.querySelector("#copy");
if (navigator.clipboard) {
  copy.hidden = false;
  const say = label("#copy span");
  copy.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(document.querySelector("#command").textContent);
      say("Copied");
    } catch {
      say("Failed");
    }
  });
}
