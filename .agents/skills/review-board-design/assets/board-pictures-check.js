() => {
  /* Review board pictures check: is every picture on the board shown whole?
   *
   * Run it on the open board, once at each check width and with each picture
   * switch setting, as the guide's "Check once" says:
   *
   *   chrome-devtools-axi eval "$(cat board-pictures-check.js)"
   *
   * The file is one function expression, so a page can also call it as
   * (<file contents>)(). It returns
   *   { ok, width, height, checked, hidden, problems: [{ picture, problem }] }
   * where `picture` is the nearest figure's id, else the picture's own id,
   * else its file name.
   *
   * It reads the page's structure rather than its pixels, because a test
   * browser draws no scrollbars: a frame that scrolls shows one only on a Mac
   * set to always show them, where the bar also squeezes the picture.
   * A picture (an img or video that is drawn) has a problem when:
   *   - it sits in a box that scrolls or cuts it: any box between it and the
   *     page with overflow other than visible whose content is bigger than the
   *     box, or with overflow: scroll at all;
   *   - it is not shown at its own shape: its drawn box's width to height
   *     differs from the picture's own by more than 2 percent (a set height,
   *     max-height, aspect-ratio or object-fit does this);
   *   - it is longer than one screen: taller than 2.2 times its width (a
   *     phone screen is about 2.17) or drawn taller than 1000 px, so it
   *     belongs on the board as crops;
   *   - it did not load, or has not loaded yet.
   * The page itself running wider than the window is a problem too.
   * Pictures hidden behind a switch or an earlier round are counted in
   * `hidden` and not checked: switch to them and run it again.
   */
  const LONG_RATIO = 2.2;
  const LONG_HEIGHT = 1000;
  const SHAPE_SLACK = 0.02;
  const PX_SLACK = 1;
  const problems = [];
  let checked = 0;
  let hidden = 0;

  function nameOf(el) {
    const fig = el.closest("figure[id]");
    if (fig) return fig.id;
    if (el.id) return el.id;
    const src = el.currentSrc || el.getAttribute("src") || "";
    return src.split(/[?#]/)[0].split("/").pop() || el.tagName.toLowerCase();
  }

  function natural(el) {
    if (el.tagName === "VIDEO") return { w: el.videoWidth, h: el.videoHeight };
    return { w: el.naturalWidth, h: el.naturalHeight };
  }

  function drawnBox(el) {
    const r = el.getBoundingClientRect();
    const s = getComputedStyle(el);
    const px = (p) => parseFloat(s[p]) || 0;
    return {
      w: r.width - px("paddingLeft") - px("paddingRight") - px("borderLeftWidth") - px("borderRightWidth"),
      h: r.height - px("paddingTop") - px("paddingBottom") - px("borderTopWidth") - px("borderBottomWidth"),
    };
  }

  function frameProblem(el) {
    for (let box = el.parentElement; box && box !== document.body && box !== document.documentElement; box = box.parentElement) {
      const s = getComputedStyle(box);
      const x = s.overflowX;
      const y = s.overflowY;
      if (x === "visible" && y === "visible") continue;
      const label = box.id ? "#" + box.id : "<" + box.tagName.toLowerCase() + (box.className ? " class=\"" + box.className + "\"" : "") + ">";
      if (x === "scroll" || y === "scroll") return "sits in " + label + ", which always scrolls";
      const tall = y !== "visible" && box.scrollHeight > box.clientHeight + PX_SLACK;
      const wide = x !== "visible" && box.scrollWidth > box.clientWidth + PX_SLACK;
      if (tall || wide) {
        const how = (x === "hidden" || x === "clip") && (y === "hidden" || y === "clip") ? "cuts it off" : "scrolls";
        return "sits in " + label + ", which " + how + " (" + box.clientWidth + " x " + box.clientHeight + " px box, " + box.scrollWidth + " x " + box.scrollHeight + " px inside)";
      }
    }
    return "";
  }

  for (const el of document.querySelectorAll("img, video")) {
    const shown = el.getClientRects().length > 0 && getComputedStyle(el).visibility !== "hidden";
    if (!shown) { hidden += 1; continue; }
    checked += 1;
    const picture = nameOf(el);
    const n = natural(el);
    if (el.tagName === "IMG" && !el.complete) { problems.push({ picture, problem: "has not loaded yet" }); continue; }
    if (!n.w || !n.h) { problems.push({ picture, problem: "did not load" }); continue; }
    const frame = frameProblem(el);
    if (frame) problems.push({ picture, problem: frame });
    const box = drawnBox(el);
    const own = n.w / n.h;
    if (box.w > 0 && box.h > 0 && Math.abs(box.w / box.h - own) / own > SHAPE_SLACK) {
      problems.push({ picture, problem: "is not shown at its own shape (drawn " + Math.round(box.w) + " x " + Math.round(box.h) + " px, picture " + n.w + " x " + n.h + " px)" });
    }
    if (n.h / n.w > LONG_RATIO || box.h > LONG_HEIGHT) {
      problems.push({ picture, problem: "is longer than one screen (picture " + n.w + " x " + n.h + " px, drawn " + Math.round(box.h) + " px tall): show it as crops" });
    }
  }

  const page = document.documentElement;
  if (page.scrollWidth > page.clientWidth + PX_SLACK) {
    problems.push({ picture: "the page", problem: "runs wider than the window (" + page.scrollWidth + " px in " + page.clientWidth + " px)" });
  }

  return { ok: problems.length === 0, width: page.clientWidth, height: innerHeight, checked, hidden, problems };
}
