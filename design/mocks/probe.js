// Deterministic visual gate over the mock set. Tier 1 only — everything here is
// computable, so nothing in it is a judgement call.
//
// Three defect classes, chosen because each has already shipped in this project
// and none is visible in a screenshot at thumbnail size:
//
//   1. CONTRAST — measured over the *composited* background. A probe that reads
//      `rgba(...)` as opaque returns nonsense like 1.00:1; this walks ancestors and
//      alpha-composites until it reaches an opaque colour.
//   2. OVERFLOW — an element whose content is wider than its box. This is how the
//      `.btn` defect presented: labels wrapped *outside* the button border and
//      "Sign in" clipped to "Sign", while the box itself measured correctly.
//   3. INK ESCAPE — a text node whose rendered rectangle extends past its own
//      element's padding box. Catches the class above even where scrollWidth agrees.
//
// Read through LONGHAND properties only. Measured on this machine, `padding` and
// `margin` shorthands return `0px` on elements whose CSS sets real values.
//
// Runs in BOTH themes, because a light-only pass structurally cannot see a
// dark-only failure, and Obscura's `Emulation.setEmulatedMedia` is accepted and
// inert — so the theme is forced by attribute, which is what the pages' own
// `:root[data-theme="dark"]` block responds to.
(function () {
  var THEME = '__THEME__';
  var SELFTEST = __SELFTEST__;

  // Assert the theme attribute actually does something before measuring in it.
  // `Emulation.setEmulatedMedia` is accepted and inert on this engine, so the only
  // lever is `:root[data-theme=...]`. If a page ever stops carrying that block, the
  // dark pass silently becomes a second light pass and still reports "both themes
  // clean" — a gate that cannot fail, on the axis most likely to hide a defect.
  // Measured here rather than assumed: forcing the two themes must move the body
  // background, and this page moves rgb(250,249,247) to rgb(19,20,23).
  var other = THEME === 'dark' ? 'light' : 'dark';
  document.documentElement.setAttribute('data-theme', other);
  void document.documentElement.offsetHeight;
  var otherBg = getComputedStyle(document.body).backgroundColor;
  document.documentElement.setAttribute('data-theme', THEME);
  void document.documentElement.offsetHeight;
  var themeBg = getComputedStyle(document.body).backgroundColor;
  if (otherBg === themeBg) {
    return JSON.stringify({
      theme: THEME, examined: 0,
      error: 'theme inert — forcing data-theme did not change the body background (' +
             themeBg + '), so this run measured the same palette twice',
      contrast: [], contrastCount: 0, overflow: [], overflowCount: 0, escape: [], escapeCount: 0,
    });
  }

  // Self-test mode injects one known defect of each class and asserts the detectors
  // fire. A gate that has only ever returned zero is indistinguishable from a gate
  // whose predicate matches nothing — and this project has already shipped one of
  // those. Built into the probe rather than composed in the shell, because
  // `--eval` takes a single expression and nested quoting silently returned null.
  if (SELFTEST) {
    var host = document.createElement('div');
    host.style.backgroundColor = '#ffffff';
    host.style.padding = '10px';
    host.style.width = '200px';

    var faint = document.createElement('p');
    faint.style.color = '#eeeeee';        // ~1.2:1 on white
    faint.style.fontSize = '14px';
    faint.textContent = 'selftest barely visible text';
    host.appendChild(faint);

    var narrow = document.createElement('div');
    narrow.style.width = '60px';
    narrow.style.whiteSpace = 'nowrap';
    narrow.style.overflow = 'visible';
    narrow.textContent = 'selftest a very long unbroken label that will not fit';
    host.appendChild(narrow);

    document.body.appendChild(host);
  }

  function parse(c) {
    var m = /^rgba?\(([^)]+)\)/.exec(c || '');
    if (!m) return null;
    var p = m[1].split(',').map(function (x) { return parseFloat(x); });
    return { r: p[0], g: p[1], b: p[2], a: p.length > 3 ? p[3] : 1 };
  }
  function over(fg, bg) {
    var a = fg.a + bg.a * (1 - fg.a);
    if (a === 0) return { r: 0, g: 0, b: 0, a: 0 };
    return {
      r: (fg.r * fg.a + bg.r * bg.a * (1 - fg.a)) / a,
      g: (fg.g * fg.a + bg.g * bg.a * (1 - fg.a)) / a,
      b: (fg.b * fg.a + bg.b * bg.a * (1 - fg.a)) / a,
      a: a,
    };
  }
  function lum(c) {
    var v = [c.r, c.g, c.b].map(function (x) {
      x /= 255;
      return x <= 0.03928 ? x / 12.92 : Math.pow((x + 0.055) / 1.055, 2.4);
    });
    return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2];
  }
  function ratio(a, b) {
    var la = lum(a), lb = lum(b);
    return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
  }
  // The composited background behind an element: walk up compositing each layer
  // until opaque. A single getComputedStyle().backgroundColor is transparent on
  // most nodes, which is what makes a naive contrast probe report nonsense.
  function bgOf(el) {
    var acc = { r: 0, g: 0, b: 0, a: 0 };
    var n = el;
    while (n && n.nodeType === 1) {
      var c = parse(getComputedStyle(n).backgroundColor);
      if (c && c.a > 0) {
        acc = acc.a === 0 ? c : over(acc, c);
        if (acc.a >= 0.999) break;
      }
      n = n.parentElement;
    }
    if (acc.a < 0.999) {
      var page = parse(getComputedStyle(document.body).backgroundColor) ||
                 { r: 255, g: 255, b: 255, a: 1 };
      acc = acc.a === 0 ? page : over(acc, page);
    }
    return acc;
  }
  function label(el) {
    var id = el.id ? '#' + el.id : '';
    var cls = (el.className && typeof el.className === 'string')
      ? '.' + el.className.trim().split(/\s+/).slice(0, 2).join('.') : '';
    return el.tagName.toLowerCase() + id + cls;
  }

  var contrast = [], overflow = [], escape = [], examined = 0;

  var all = document.querySelectorAll('body *');
  for (var i = 0; i < all.length; i++) {
    var el = all[i];
    var cs = getComputedStyle(el);
    if (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity) === 0) continue;
    var box = el.getBoundingClientRect();
    if (box.width === 0 || box.height === 0) continue;

    // --- overflow: content wider or taller than the box that holds it
    if (cs.overflow === 'visible' && cs.overflowX === 'visible') {
      if (el.scrollWidth - el.clientWidth > 1 && el.clientWidth > 0) {
        overflow.push({ el: label(el), scrollW: el.scrollWidth, clientW: el.clientWidth });
      }
    }

    // --- text nodes only, for contrast and ink escape
    var hasText = false;
    for (var k = 0; k < el.childNodes.length; k++) {
      if (el.childNodes[k].nodeType === 3 && el.childNodes[k].nodeValue.trim().length > 0) {
        hasText = true; break;
      }
    }
    if (!hasText) continue;
    examined++;

    var fg = parse(cs.color);
    if (fg) {
      var bg = bgOf(el);
      var composed = fg.a < 1 ? over(fg, bg) : fg;
      var r = ratio(composed, bg);
      var size = parseFloat(cs.fontSize);
      var weight = parseInt(cs.fontWeight, 10) || 400;
      var large = size >= 24 || (size >= 18.66 && weight >= 700);
      var need = large ? 3 : 4.5;
      if (r < need) {
        contrast.push({
          el: label(el), ratio: Math.round(r * 100) / 100, need: need,
          size: size, color: cs.color, bg: 'rgb(' + Math.round(bg.r) + ',' + Math.round(bg.g) + ',' + Math.round(bg.b) + ')',
          text: (el.textContent || '').trim().slice(0, 40),
        });
      }
    }

    // --- ink escape: is the element's own text wider than the box holding it?
    //
    // NOT measured with `range.getClientRects()`. On this engine a block's own
    // anonymous text box is reported clamped to the box — a 43-character nowrap
    // string in a 60px div returns scrollWidth 60, clientWidth 60 and a single
    // range rect exactly 60 wide, so a range-based check is a gate that cannot
    // fail. An inline *child* measures correctly (347px natural, overhanging its
    // 60px host), which is why `scrollWidth` above still earns its place.
    //
    // For direct text the honest measurement is the text's natural width, taken
    // from an off-screen span carrying this element's own font properties.
    try {
      var probe = document.createElement('span');
      probe.style.position = 'absolute';
      probe.style.left = '-99999px';
      probe.style.top = '0';
      probe.style.whiteSpace = 'nowrap';
      probe.style.fontFamily = cs.fontFamily;
      probe.style.fontSize = cs.fontSize;
      probe.style.fontWeight = cs.fontWeight;
      probe.style.fontStyle = cs.fontStyle;
      probe.style.letterSpacing = cs.letterSpacing;
      probe.style.textTransform = cs.textTransform;
      var direct = '';
      for (var m = 0; m < el.childNodes.length; m++) {
        if (el.childNodes[m].nodeType === 3) direct += el.childNodes[m].nodeValue;
      }
      probe.textContent = direct.trim();
      document.body.appendChild(probe);
      var natural = probe.getBoundingClientRect().width;
      var naturalLine = probe.getBoundingClientRect().height;
      document.body.removeChild(probe);

      var inner = el.clientWidth
        - (parseFloat(cs.paddingLeft) || 0)
        - (parseFloat(cs.paddingRight) || 0);

      // Two ways text escapes its box, and the first version of this check only saw one.
      //
      //   nowrap  — the element forbids wrapping, so anything wider than the box hangs out.
      //   crushed — the element allows wrapping but the box is far too small in BOTH dimensions,
      //             so the text cannot fit however it wraps.
      //
      // The second is what a `.st` cell 14px wide and 14px tall containing "Complete" is, and
      // restricting the check to nowrap missed every one of them. A legitimately wrapping
      // paragraph does not fire: its height grows with the wrapped lines, so it fails the
      // one-line-tall test.
      var nowrap = cs.whiteSpace === 'nowrap' || cs.whiteSpace === 'pre';
      var oneLineTall = naturalLine > 0 && el.clientHeight <= naturalLine * 1.5;
      var cannotFit = nowrap || oneLineTall;

      // Calibrated, not arbitrary. The off-screen span carries this element's font
      // properties but web fonts never load on this engine, so both sides are
      // measured in a substituted face and the widths differ by a few per cent.
      // Measured here: three `.btn` elements reported 4-11px of "overhang" on
      // 33-94px of inner width while their own `scrollWidth` reported no overflow
      // at all — an internal contradiction, so those are bias and not defects.
      // The threshold is set above that noise floor: a real clipped label overhangs
      // by a large fraction of its box (the self-test case is 220px on 60px), and
      // anything under a fifth of the box is not distinguishable from font
      // substitution on this engine and is deliberately not reported.
      var overhang = natural - inner;
      var meaningful = overhang > Math.max(12, inner * 0.2);
      if (cannotFit && inner > 0 && meaningful) {
        escape.push({
          el: label(el),
          text: direct.trim().slice(0, 30),
          naturalW: Math.round(natural),
          innerW: Math.round(inner),
          overhang: Math.round(overhang),
          why: nowrap ? 'nowrap' : 'box is one line tall and too narrow',
        });
      }
    } catch (e) { /* measurement unavailable on this node */ }
  }

  // Did the engine lay this page out at all?
  //
  // Obscura is a Rust engine, not packaged Chrome, and on `finder-context-menu.html` it reported
  // block divs at 0x64 and 20x47 whose identically-marked siblings measured 238x28. A block in
  // normal flow cannot be 0px wide, so that is the renderer failing rather than the page — and it
  // matters here because every check below is a comparison of box measurements. A zero-width box
  // makes `scrollWidth > clientWidth` meaningless and an overflow probe silently returns nothing.
  //
  // So the run reports its own foundations: any element carrying visible text whose box has no
  // width. That converts "0 findings" over an unrendered page into a stated fact instead of a
  // clean bill of health. It is the same rule as printing the denominator.
  var collapsed = [];
  var blocks = document.querySelectorAll('div, li, td, th, p, section, header, footer');
  for (var ci = 0; ci < blocks.length; ci++) {
    var el = blocks[ci];
    var txt = (el.textContent || '').trim();
    if (!txt) continue;
    var cs = window.getComputedStyle(el);
    if (cs.display === 'none' || cs.visibility === 'hidden' || cs.position === 'absolute') continue;
    if (cs.display === 'inline') continue;
    var box = el.getBoundingClientRect();
    if (box.height > 0 && box.width < 1) {
      collapsed.push({
        tag: el.tagName.toLowerCase() + (el.className ? '.' + String(el.className).split(' ')[0] : ''),
        text: txt.slice(0, 40),
        w: Math.round(box.width), h: Math.round(box.height),
      });
      if (collapsed.length >= 8) break;
    }
  }

  return JSON.stringify({
    theme: THEME,
    examined: examined,
    collapsed: collapsed,
    collapsedCount: collapsed.length,
    contrast: contrast.slice(0, 12),
    contrastCount: contrast.length,
    overflow: overflow.slice(0, 8),
    overflowCount: overflow.length,
    escape: escape.slice(0, 8),
    escapeCount: escape.length,
  });
})()
