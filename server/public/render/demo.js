// Lays out one iframe per sample and width; each frame reports its size.
(() => {
  const names = ["standard", "addressed", "stamp", "stamp-long-link", "addressed-long", "stamp-jo", "plain"];
  const widths = [384, 576, 360, 512];
  const frames = document.getElementById("frames");
  for (const name of names) {
    for (const dots of widths) {
      const fig = document.createElement("figure");
      const cap = document.createElement("figcaption");
      cap.textContent = `${name} at ${dots} dots`;
      const f = document.createElement("iframe");
      f.width = String(dots);
      f.height = "200";
      f.src = `index.html?sample=${encodeURIComponent(name)}&dots=${dots}`;
      fig.append(cap, f);
      frames.append(fig);
    }
  }
  window.addEventListener("message", (e) => {
    for (const f of frames.querySelectorAll("iframe")) {
      if (f.contentWindow === e.source && e.data && e.data.facsimile) {
        f.height = String(e.data.facsimile.height);
        f.title = JSON.stringify(e.data.fits);
      }
    }
  });
})();
