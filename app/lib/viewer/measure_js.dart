/// Script injected into the model-viewer page. It owns picking points on the mesh (model-viewer's
/// positionAndNormalFromPoint), the two dots and the line, and the screenshot. All numbers go back
/// to Dart over the `Measure` and `Shot` channels; Dart owns the scale, so nothing here knows units.
const measureScript = r'''
(function () {
  const mv = document.querySelector('model-viewer');
  const send = (name, text) => { try { window[name].postMessage(text); } catch (e) {} };
  const style = document.createElement('style');
  style.textContent =
    '.mw-dot{width:18px;height:18px;margin:-9px 0 0 -9px;border-radius:50%;background:#35E0B8;' +
    'border:3px solid #0E1012;box-shadow:0 0 0 2px #35E0B8;pointer-events:none}';
  document.head.appendChild(style);
  const cv = document.createElement('canvas');
  cv.style.cssText = 'position:fixed;left:0;top:0;width:100%;height:100%;pointer-events:none;z-index:2';
  document.body.appendChild(cv);

  let on = false, pts = [], down = null, multi = false, active = 0;

  function clearDots() {
    mv.querySelectorAll('.mw-dot').forEach((e) => e.remove());
    pts = [];
    draw();
  }

  function addDot(i, hit) {
    const d = document.createElement('div');
    d.className = 'mw-dot';
    d.slot = 'hotspot-mw' + i;
    const p = hit.position, n = hit.normal;
    d.dataset.position = p.x + ' ' + p.y + ' ' + p.z;
    d.dataset.normal = n.x + ' ' + n.y + ' ' + n.z;
    mv.appendChild(d);
  }

  function draw() {
    const r = window.devicePixelRatio || 1;
    const w = cv.clientWidth, h = cv.clientHeight;
    if (cv.width !== w * r || cv.height !== h * r) { cv.width = w * r; cv.height = h * r; }
    const g = cv.getContext('2d');
    g.setTransform(r, 0, 0, r, 0, 0);
    g.clearRect(0, 0, w, h);
    if (pts.length < 2) return;
    const a = mv.queryHotspot('hotspot-mw0'), b = mv.queryHotspot('hotspot-mw1');
    if (!a || !b || !a.canvasPosition || !b.canvasPosition) return;
    g.lineWidth = 3;
    g.strokeStyle = '#35E0B8';
    g.setLineDash([8, 6]);
    g.beginPath();
    g.moveTo(a.canvasPosition.x, a.canvasPosition.y);
    g.lineTo(b.canvasPosition.x, b.canvasPosition.y);
    g.stroke();
  }
  mv.addEventListener('camera-change', draw);
  (function loop() { if (pts.length === 2) draw(); requestAnimationFrame(loop); })();

  function pick(x, y) {
    const rect = mv.getBoundingClientRect();
    const hit = mv.positionAndNormalFromPoint(x - rect.left, y - rect.top);
    if (!hit) { send('Measure', JSON.stringify({ miss: true, n: pts.length })); return; }
    if (pts.length === 2) clearDots();
    addDot(pts.length, hit);
    pts.push(hit.position);
    if (pts.length === 1) { send('Measure', JSON.stringify({ n: 1 })); return; }
    const a = pts[0], b = pts[1];
    const d = Math.hypot(a.x - b.x, a.y - b.y, a.z - b.z);
    send('Measure', JSON.stringify({ n: 2, d: d }));
    draw();
  }

  mv.addEventListener('pointerdown', (e) => {
    active++;
    if (active > 1) multi = true;
    if (active === 1) { down = { x: e.clientX, y: e.clientY, t: Date.now() }; multi = false; }
  });
  mv.addEventListener('pointerup', (e) => {
    active = Math.max(0, active - 1);
    if (active > 0 || !on || !down || multi) return;
    const d = down; down = null;
    if (Math.hypot(e.clientX - d.x, e.clientY - d.y) > 10 || Date.now() - d.t > 600) return;
    pick(e.clientX, e.clientY);
  });
  mv.addEventListener('pointercancel', () => { active = 0; down = null; });

  window.mwMeasure = (v) => { on = !!v; if (!on) clearDots(); };
  window.mwClear = clearDots;
  window.mwShot = async (bg) => {
    try {
      const blob = await mv.toBlob({ mimeType: 'image/png', idealAspect: false });
      const img = await createImageBitmap(blob);
      const c = document.createElement('canvas');
      c.width = img.width; c.height = img.height;
      const g = c.getContext('2d');
      g.fillStyle = bg; g.fillRect(0, 0, c.width, c.height);
      g.drawImage(img, 0, 0);
      send('Shot', c.toDataURL('image/jpeg', 0.92).split(',')[1]);
    } catch (e) { send('Shot', 'ERR:' + e); }
  };
})();
''';
