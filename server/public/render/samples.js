// Sample transmissions for demo.html and index.html?sample=<name>&dots=<n>.
// The board's sample fax (docs/design/wording.md, "Sample content"). The
// date is built in local time so the sheet reads 09:14 wherever it is drawn.
(() => {
  const date = new Date(2026, 11, 12, 9, 14).toISOString();
  // from.handle is the sender's handle (docs/plans/2026-12-12-deep-links.md);
  // sheets with the reply check print the sender's link from it.
  const margot = { name: "Margot", number: "+15105550188", handle: "7K3M9QXA2F" };
  const message = "<p>Saturday, 7pm. Bring the good olive oil and nothing else. Reply by fax.</p>";
  const t = (to, html, from) => ({
    id: "00000000-0000-4000-8000-000000000218",
    ref: "FX-000218",
    from: from || margot,
    to: { name: to, number: "+14155550142" },
    date,
    pages: 3,
    html,
    photos: 0,
  });
  // A 64 x 40 grey ramp as a data URL, built here so no file is needed.
  const ramp = (() => {
    const c = document.createElement("canvas");
    c.width = 64;
    c.height = 40;
    const x = c.getContext("2d");
    const g = x.createLinearGradient(0, 0, 64, 0);
    g.addColorStop(0, "#000");
    g.addColorStop(1, "#fff");
    x.fillStyle = g;
    x.fillRect(0, 0, 64, 40);
    x.fillStyle = "#000";
    x.beginPath();
    x.arc(44, 20, 12, 0, Math.PI * 2);
    x.fill();
    return c.toDataURL("image/png");
  })();
  window.facsimileSamples = {
    standard: {
      transmission: t(
        "Nicholas",
        `<article data-form="standard" data-checks="urgent reply"><h1>Dinner at ours</h1>${message}</article>`,
      ),
    },
    addressed: {
      transmission: t("Nicholas", `<article data-form="addressed"><h1>Dinner at ours</h1>${message}</article>`),
    },
    stamp: {
      transmission: t(
        "Mike",
        `<article data-form="stamp" data-checks="reply"><h1>Dinner at ours</h1>${message}</article>`,
      ),
    },
    banner: {
      transmission: t(
        "Nicholas",
        `<article data-form="banner" data-checks="reply"><h1>Dinner at ours</h1>${message}</article>`,
      ),
    },
    urgent: {
      transmission: t(
        "Nicholas",
        `<article data-form="urgent" data-checks="reply"><h1>Dinner at ours</h1>${message}</article>`,
      ),
    },
    light: {
      transmission: t("Nicholas", `<article data-form="light"><h1>Dinner at ours</h1>${message}</article>`),
    },
    count: {
      transmission: t("Nicholas", `<article data-form="count"><h1>Dinner at ours</h1>${message}</article>`),
    },
    inverse: {
      transmission: t("Ines", `<article data-form="inverse"><h1>Dinner at ours</h1>${message}</article>`),
    },
    attention: {
      transmission: t("Bartholomew", `<article data-form="attention"><h1>Dinner at ours</h1>${message}</article>`),
    },
    poster: {
      transmission: t("Alastair", `<article data-form="poster"><h1>Dinner at ours</h1>${message}</article>`),
    },
    routing: {
      transmission: t("Jonathan", `<article data-form="routing"><h1>Dinner at ours</h1>${message}</article>`),
    },
    phone: {
      transmission: t(
        "Josh",
        `<article data-form="phone" data-checks="faxed reply"><h1>Dinner at ours</h1>${message}</article>`,
      ),
    },
    gift: {
      transmission: t(
        "Nicholas",
        `<article data-form="gift" data-checks="wait reply"><h1>Dinner at ours</h1>${message}</article>`,
      ),
    },
    "gift-jo": {
      transmission: t("Jo", `<article data-form="gift" data-checks="care"><p>For the long tables.</p></article>`),
    },
    "gift-long": {
      transmission: t("Mary Elizabeth", `<article data-form="gift"><h1>Dinner at ours</h1>${message}</article>`, {
        name: "Margot and Bartholomew Featherstone",
        number: "+151****0188",
        handle: "Z9Y8X7W6V5",
      }),
    },
    "stamp-long-link": {
      transmission: t(
        "Mike",
        `<article data-form="stamp" data-checks="reply"><h1>Dinner at ours</h1>${message}</article>`,
        { name: "Margot and Bartholomew Featherstone", number: "+15105550188", handle: "Z9Y8X7W6V5" },
      ),
    },
    "addressed-long": {
      transmission: t("Bartholomew", `<article data-form="addressed"><h1>Dinner at ours</h1>${message}</article>`),
    },
    "stamp-jo": {
      transmission: t(
        "Jo",
        `<article data-form="stamp" data-checks="shred"><h1>Noodles</h1><p>Thursday at 12:30? The place with the long tables.</p></article>`,
      ),
    },
    plain: {
      transmission: t(
        "Nicholas",
        `<article><h1>Shared photo</h1><p>The view from the office.</p><img src="photo:0"><ul><li>One</li><li><b>Two</b></li></ul><p class="center">Centred</p></article>`,
      ),
      photos: [ramp],
    },
    // A self send: the server sets `self`, and the form and header are left off.
    self: {
      transmission: {
        ...t(
          "Nicholas",
          `<article data-form="stamp"><h1>Shared photo</h1><p>The view from the office.</p><img src="photo:0"><ul><li>One</li><li><b>Two</b></li></ul><p class="center">Centred</p></article>`,
        ),
        self: true,
      },
      photos: [ramp],
    },
  };
})();
