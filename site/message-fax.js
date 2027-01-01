// The page for a fax in an iMessage (messageFaxPage in server/src/links.ts).
// The secret is after the #, so the browser sends it nowhere by itself; this
// sends it in a header. The fax is drawn by the renderer in the frame.
(() => {
  const note = document.querySelector("[data-fax-note]");
  const frame = document.querySelector("[data-fax]");
  const id = location.pathname.split("/")[2];
  const secret = new URLSearchParams(location.hash.slice(1)).get("k");

  const get = async (path) => {
    const r = await fetch(`/api/v1/faxes/${encodeURIComponent(id)}/link${path}`, {
      headers: { "facsimile-secret": secret },
    });
    if (!r.ok) throw new Error(String(r.status));
    return r;
  };

  const renderer = async () => {
    for (let i = 0; i < 200; i++) {
      const ready = frame.contentWindow?.facsimile?.render;
      if (ready) return frame.contentWindow.facsimile;
      await new Promise((done) => setTimeout(done, 50));
    }
    throw new Error("no renderer");
  };

  const show = async () => {
    if (!secret) throw new Error("404");
    const { fax } = await (await get("")).json();
    if (!fax) {
      note.textContent = "This fax has printed and is no longer held.";
      return;
    }
    const photos = await Promise.all(
      Array.from({ length: fax.photos }, async (_, n) => URL.createObjectURL(await (await get(`/photos/${n}`)).blob())),
    );
    frame.hidden = false;
    const dots = Math.min(384, frame.parentElement.clientWidth - 48);
    const size = await (await renderer()).render(fax, { dots, photos });
    frame.width = size.width;
    frame.height = size.height;
    note.textContent = `From ${fax.from.name}. ${fax.ref}.`;
  };

  show().catch((e) => {
    frame.hidden = true;
    note.textContent =
      e.message === "404"
        ? "This fax is no longer held. A fax is kept for 99 hours, and its sender can take it back."
        : "The fax could not be loaded. Load the page again.";
  });
})();
