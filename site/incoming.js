// The first picture: a fax arriving. The page loads with the sheet already
// out of the slot (incoming.png). When the picture is in view, this swaps in
// the GIF of it feeding out and starts the receive sound with it, quietly: the
// level is baked into the file, because iOS ignores a media element's volume.
// Browsers that block sound until the visitor interacts play the picture
// alone; tapping the picture runs both again. Reduced motion keeps the still.
(() => {
  const img = document.querySelector("[data-incoming]");
  if (!img || matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  const dark = matchMedia("(prefers-color-scheme: dark)");
  const source = img.parentElement.querySelector("source");
  const gif = () => (dark.matches ? "/img/incoming-dark.gif" : "/img/incoming.gif");
  const sound = new Audio("/sound/fax-receive.mp3");
  sound.preload = "auto";
  let runs = 0;

  const run = () => {
    // A new fragment makes a new image, so the GIF starts from its first frame.
    const url = `${gif()}#${++runs}`;
    if (source) source.srcset = url;
    img.src = url;
    sound.currentTime = 0;
    sound.play().catch(() => {});
  };

  // Fetch both before starting, so neither waits on the network once going.
  const ready = (el, event) =>
    new Promise((done) => {
      el.addEventListener(event, done, { once: true });
      el.addEventListener("error", done, { once: true });
    });
  const pre = new Image();
  const loaded = ready(pre, "load");
  pre.src = gif();
  sound.load();
  // iOS loads no audio before a tap, so the sound gets 1.5 s and no longer.
  const heard = Promise.race([ready(sound, "canplaythrough"), new Promise((done) => setTimeout(done, 1500))]);

  // Start once half the picture is on screen: on load where it is above the
  // fold, and on the way down where it sits under it.
  const seen = new Promise((done) => {
    const io = new IntersectionObserver(
      (entries) => {
        if (entries.some((e) => e.isIntersecting)) {
          io.disconnect();
          done();
        }
      },
      { threshold: 0.5 },
    );
    io.observe(img);
  });

  Promise.all([loaded, heard, seen]).then(() => {
    run();
    img.addEventListener("click", run);
    img.style.cursor = "pointer";
  });
})();
