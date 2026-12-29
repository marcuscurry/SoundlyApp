/* Soundly Animated Dual-Rail & Train Silhouettes Backdrop
 * 1:1 HTML5 Canvas port of iOS `AuthTransitTracksBackdropView.swift`
 * (Aero N700 bullet trains, Chevrons with curved velocity wakes, and 1/2 Line Pucks).
 */
(() => {
  const canvas = document.getElementById("tracks-backdrop");
  if (!canvas) return;
  const ctx = canvas.getContext("2d");
  if (!ctx) return;

  const toggleBtn = document.getElementById("backdrop-motion-toggle");
  const toggleLabel = document.getElementById("backdrop-motion-label");
  const pauseIcon = document.getElementById("backdrop-icon-pause");
  const playIcon = document.getElementById("backdrop-icon-play");

  const LINE1_RGB = [41, 168, 56];   // Color(red: 0.16, green: 0.66, blue: 0.22)
  const LINE2_RGB = [0, 143, 224];   // Color(red: 0.00, green: 0.56, blue: 0.88)

  function rgba(rgb, alpha) {
    return `rgba(${rgb[0]}, ${rgb[1]}, ${rgb[2]}, ${alpha})`;
  }

  function sampleCubic(p0, p1, p2, p3, samples = 110) {
    const pts = [];
    for (let step = 0; step <= samples; step++) {
      const t = step / samples;
      const mt = 1 - t;
      const mt2 = mt * mt;
      const t2 = t * t;
      pts.push({
        x: mt2 * mt * p0.x + 3 * mt2 * t * p1.x + 3 * mt * t2 * p2.x + t2 * t * p3.x,
        y: mt2 * mt * p0.y + 3 * mt2 * t * p1.y + 3 * mt * t2 * p2.y + t2 * t * p3.y,
      });
    }
    return pts;
  }

  const CORRIDOR_SPECS = [
    {
      isLine1: true,
      gauge: 8.0,
      tieFlowSpeed: 22,
      trainSpeed: 64,
      direction: 1,
      trains: [
        { offsetFraction: 0.14, style: "aeroN700" },
        { offsetFraction: 0.64, style: "chevrons" },
      ],
      normalizedPoints: sampleCubic(
        { x: -0.12, y: 0.12 },
        { x: 0.28, y: 0.07 },
        { x: 0.64, y: 0.22 },
        { x: 1.12, y: 0.35 }
      ),
    },
    {
      isLine1: false,
      gauge: 8.4,
      tieFlowSpeed: -18,
      trainSpeed: 52,
      direction: -1,
      trains: [
        { offsetFraction: 0.46, style: "linePucks" },
        { offsetFraction: 0.96, style: "aeroN700" },
      ],
      normalizedPoints: sampleCubic(
        { x: -0.12, y: 0.35 },
        { x: 0.24, y: 0.45 },
        { x: 0.62, y: 0.20 },
        { x: 1.12, y: 0.10 }
      ),
    },
    {
      isLine1: true,
      gauge: 8.4,
      tieFlowSpeed: 28,
      trainSpeed: 78,
      direction: 1,
      trains: [
        { offsetFraction: 0.76, style: "chevrons" },
        { offsetFraction: 0.26, style: "aeroN700" },
      ],
      normalizedPoints: sampleCubic(
        { x: -0.12, y: 0.66 },
        { x: 0.28, y: 0.53 },
        { x: 0.72, y: 0.78 },
        { x: 1.12, y: 0.68 }
      ),
    },
    {
      isLine1: false,
      gauge: 8.0,
      tieFlowSpeed: 16,
      trainSpeed: 58,
      direction: 1,
      trains: [
        { offsetFraction: 0.30, style: "aeroN700" },
        { offsetFraction: 0.80, style: "chevrons" },
      ],
      normalizedPoints: sampleCubic(
        { x: -0.12, y: 0.90 },
        { x: 0.32, y: 0.95 },
        { x: 0.68, y: 0.80 },
        { x: 1.12, y: 0.89 }
      ),
    },
    {
      isLine1: true,
      gauge: 7.4,
      tieFlowSpeed: -21,
      trainSpeed: 70,
      direction: -1,
      trains: [{ offsetFraction: 0.06, style: "linePucks" }],
      normalizedPoints: sampleCubic(
        { x: 0.13, y: -0.10 },
        { x: 0.05, y: 0.34 },
        { x: 0.23, y: 0.70 },
        { x: 0.09, y: 1.10 }
      ),
    },
  ];

  function buildPixelTrack(normalizedPoints, width, height, gauge) {
    const count = normalizedPoints.length;
    const rawPoints = new Array(count);
    const cum = new Array(count);

    for (let i = 0; i < count; i++) {
      const pt = {
        x: normalizedPoints[i].x * width,
        y: normalizedPoints[i].y * height,
      };
      rawPoints[i] = pt;
      if (i === 0) {
        cum[i] = 0;
      } else {
        const prev = rawPoints[i - 1];
        cum[i] = cum[i - 1] + Math.hypot(pt.x - prev.x, pt.y - prev.y);
      }
    }

    const samples = new Array(count);
    for (let i = 0; i < count; i++) {
      const prev = rawPoints[Math.max(0, i - 1)];
      const next = rawPoints[Math.min(count - 1, i + 1)];
      const dx = next.x - prev.x;
      const dy = next.y - prev.y;
      const len = Math.max(1e-6, Math.hypot(dx, dy));
      const tx = dx / len;
      const ty = dy / len;
      samples[i] = {
        point: rawPoints[i],
        tangent: { x: tx, y: ty },
        normal: { x: -ty, y: tx },
      };
    }

    const halfG = gauge * 0.5;
    const centerPath = new Path2D();
    const leftRailPath = new Path2D();
    const rightRailPath = new Path2D();

    for (let i = 0; i < count; i++) {
      const s = samples[i];
      const lx = s.point.x - s.normal.x * halfG;
      const ly = s.point.y - s.normal.y * halfG;
      const rx = s.point.x + s.normal.x * halfG;
      const ry = s.point.y + s.normal.y * halfG;
      if (i === 0) {
        centerPath.moveTo(s.point.x, s.point.y);
        leftRailPath.moveTo(lx, ly);
        rightRailPath.moveTo(rx, ry);
      } else {
        centerPath.lineTo(s.point.x, s.point.y);
        leftRailPath.lineTo(lx, ly);
        rightRailPath.lineTo(rx, ry);
      }
    }

    const totalLength = Math.max(1, cum[count - 1] || 1);

    return {
      samples,
      cumulativeLengths: cum,
      totalLength,
      centerPath,
      leftRailPath,
      rightRailPath,
      sampleAt(distance) {
        const first = samples[0];
        const last = samples[count - 1];
        if (distance <= 0) {
          return {
            point: {
              x: first.point.x + first.tangent.x * distance,
              y: first.point.y + first.tangent.y * distance,
            },
            tangent: first.tangent,
            normal: first.normal,
          };
        }
        if (distance >= totalLength) {
          const over = distance - totalLength;
          return {
            point: {
              x: last.point.x + last.tangent.x * over,
              y: last.point.y + last.tangent.y * over,
            },
            tangent: last.tangent,
            normal: last.normal,
          };
        }
        let lo = 0;
        let hi = count - 1;
        while (lo < hi - 1) {
          const mid = (lo + hi) >> 1;
          if (cum[mid] <= distance) {
            lo = mid;
          } else {
            hi = mid;
          }
        }
        const span = Math.max(1e-6, cum[hi] - cum[lo]);
        const frac = (distance - cum[lo]) / span;
        const a = samples[lo];
        const b = samples[hi];
        return {
          point: {
            x: a.point.x + (b.point.x - a.point.x) * frac,
            y: a.point.y + (b.point.y - a.point.y) * frac,
          },
          tangent: {
            x: a.tangent.x + (b.tangent.x - a.tangent.x) * frac,
            y: a.tangent.y + (b.tangent.y - a.tangent.y) * frac,
          },
          normal: {
            x: a.normal.x + (b.normal.x - a.normal.x) * frac,
            y: a.normal.y + (b.normal.y - a.normal.y) * frac,
          },
        };
      },
    };
  }

  function traceBulletBody(target, hw, noseLen, tailLen, noseCurvePull) {
    const noseTipX = noseLen;
    const shoulderX = noseLen * 0.14;
    const tailX = -tailLen;
    const tailCorner = Math.min(2.2 * (hw / 4.1), hw * 0.55);
    const tailBodyEndX = tailX + tailCorner;

    target.beginPath();
    target.moveTo(tailBodyEndX, -hw);
    target.lineTo(shoulderX, -hw);
    target.bezierCurveTo(noseLen * noseCurvePull, -hw, noseTipX, -hw * 0.36, noseTipX, 0);
    target.bezierCurveTo(noseTipX, hw * 0.36, noseLen * noseCurvePull, hw, shoulderX, hw);
    target.lineTo(tailBodyEndX, hw);
    target.quadraticCurveTo(tailX, hw, tailX, hw - tailCorner);
    target.lineTo(tailX, -hw + tailCorner);
    target.quadraticCurveTo(tailX, -hw, tailBodyEndX, -hw);
    target.closePath();
  }

  function traceVisor(target, S) {
    const baseX = 2.6 * S;
    const outerApexX = 4.8 * S;
    const innerApexX = 3.2 * S;
    const span = 2.5 * S;
    target.beginPath();
    target.moveTo(baseX, -span);
    target.quadraticCurveTo(outerApexX, 0, baseX, span);
    target.quadraticCurveTo(innerApexX, 0, baseX, -span);
    target.closePath();
  }

  function traceDualHeadlightCones(target, lampOffset, outerFlare, innerFlare, lampX, coneEndX, S) {
    const ly = -lampOffset;
    target.beginPath();
    target.moveTo(lampX, ly - 0.5 * S);
    target.lineTo(coneEndX, ly - outerFlare);
    target.lineTo(coneEndX, ly + innerFlare);
    target.lineTo(lampX, ly + 0.5 * S);
    target.closePath();

    const ry = lampOffset;
    target.moveTo(lampX, ry - 0.5 * S);
    target.lineTo(coneEndX, ry - innerFlare);
    target.lineTo(coneEndX, ry + outerFlare);
    target.lineTo(lampX, ry + 0.5 * S);
    target.closePath();
  }

  function traceChevron(target, hw, tipOffset, tailOffset, notchOffset) {
    target.beginPath();
    target.moveTo(tipOffset, 0);
    target.lineTo(-tailOffset, hw);
    target.lineTo(-notchOffset, 0);
    target.lineTo(-tailOffset, -hw);
    target.closePath();
  }

  function traceCapsule(target, x, y, width, height) {
    const r = Math.min(width, height) * 0.5;
    target.beginPath();
    target.moveTo(x + r, y);
    target.lineTo(x + width - r, y);
    target.arc(x + width - r, y + r, r, -Math.PI * 0.5, Math.PI * 0.5);
    target.lineTo(x + r, y + height);
    target.arc(x + r, y + r, r, Math.PI * 0.5, -Math.PI * 0.5);
    target.closePath();
  }

  function drawDualRailTrack(pxTrack, rgb, gauge, tieOffset, isDark) {
    ctx.save();
    ctx.lineCap = "round";
    ctx.lineJoin = "round";

    // 1. Trackbed ballast halo
    ctx.strokeStyle = rgba(rgb, isDark ? 0.11 : 0.08);
    ctx.lineWidth = gauge + 7.5;
    ctx.stroke(pxTrack.centerPath);

    // 2. Flowing railroad cross-ties
    const tieThickness = Math.max(2.0, gauge * 0.27);
    const tiePitch = gauge * 1.15;
    const tieGap = Math.max(5.5, tiePitch - tieThickness);
    ctx.strokeStyle = rgba(rgb, isDark ? 0.34 : 0.26);
    ctx.lineWidth = gauge + 4.2;
    ctx.lineCap = "butt";
    ctx.setLineDash([tieThickness, tieGap]);
    ctx.lineDashOffset = -tieOffset;
    ctx.stroke(pxTrack.centerPath);

    // 3. Parallel continuous left & right rails
    ctx.setLineDash([]);
    ctx.lineCap = "round";
    ctx.strokeStyle = rgba(rgb, isDark ? 0.60 : 0.50);
    ctx.lineWidth = Math.max(1.45, gauge * 0.20);
    ctx.stroke(pxTrack.leftRailPath);
    ctx.stroke(pxTrack.rightRailPath);
    ctx.restore();
  }

  function drawAeroN700(rgb, shadowOffset, S, isDark) {
    const lampX = 7.6 * S;
    const coneEndX = (7.6 + 8.4) * S;
    const warmRgb = isDark ? [255, 244, 184] : [255, 224, 102];
    const cabVisor = isDark ? "rgb(11, 20, 23)" : "rgb(22, 36, 41)";

    // 1. Twin warm-ivory headlight cones
    traceDualHeadlightCones(ctx, 1.45 * S, 2.75 * S, 0.78 * S, lampX, coneEndX, S);
    const grad = ctx.createLinearGradient(lampX, 0, coneEndX, 0);
    grad.addColorStop(0.0, rgba(warmRgb, isDark ? 0.92 : 0.86));
    grad.addColorStop(0.55, rgba(warmRgb, 0.38));
    grad.addColorStop(1.0, rgba(warmRgb, 0.0));
    ctx.fillStyle = grad;
    ctx.fill();

    // 2. Drop shadow + bullet body + crisp white casing
    ctx.save();
    ctx.translate(shadowOffset.x, shadowOffset.y);
    traceBulletBody(ctx, 4.1 * S, 10.2 * S, 7.6 * S, 0.62);
    ctx.fillStyle = isDark ? "rgba(0, 0, 0, 0.38)" : "rgba(0, 0, 0, 0.14)";
    ctx.fill();
    ctx.restore();

    traceBulletBody(ctx, 4.1 * S, 10.2 * S, 7.6 * S, 0.62);
    ctx.fillStyle = rgba(rgb, 1.0);
    ctx.fill();
    ctx.strokeStyle = "#ffffff";
    ctx.lineWidth = 1.15 * S;
    ctx.stroke();

    // 3. Aero fuselage spine stripe
    ctx.beginPath();
    ctx.moveTo(-1.2 * S, 0);
    ctx.lineTo(-6.0 * S, 0);
    ctx.strokeStyle = "rgba(255, 255, 255, 0.48)";
    ctx.lineWidth = 1.0 * S;
    ctx.lineCap = "round";
    ctx.stroke();

    // 4. Recessed wrap-around cockpit visor
    traceVisor(ctx, S);
    ctx.fillStyle = cabVisor;
    ctx.fill();
    ctx.strokeStyle = "rgba(255, 255, 255, 0.85)";
    ctx.lineWidth = 0.65 * S;
    ctx.stroke();

    // 5. Angled dual headlamps (±14 deg)
    const deg14 = (14 * Math.PI) / 180;
    for (const side of [-1, 1]) {
      ctx.save();
      ctx.translate(lampX, side * 1.45 * S);
      ctx.rotate(side * deg14);
      ctx.beginPath();
      ctx.ellipse(0, 0, 1.15 * S, 0.85 * S, 0, 0, Math.PI * 2);
      ctx.fillStyle = rgba(warmRgb, 1.0);
      ctx.fill();
      ctx.restore();
    }
  }

  function drawChevron(rgb, shadowOffset, S, isDark) {
    ctx.save();
    ctx.translate(shadowOffset.x, shadowOffset.y);
    traceChevron(ctx, 5.3 * S, 6.0 * S, 4.2 * S, 1.7 * S);
    ctx.fillStyle = isDark ? "rgba(0, 0, 0, 0.36)" : "rgba(0, 0, 0, 0.13)";
    ctx.fill();
    ctx.restore();

    traceChevron(ctx, 5.3 * S, 6.0 * S, 4.2 * S, 1.7 * S);
    ctx.fillStyle = rgba(rgb, 1.0);
    ctx.fill();
    ctx.strokeStyle = "#ffffff";
    ctx.lineWidth = 1.3 * S;
    ctx.lineJoin = "round";
    ctx.stroke();
  }

  function drawLinePuck(rgb, badgeText, shadowOffset, trackAngleRad, S, isDark) {
    const length = 16.8 * S;
    const width = 12.0 * S;

    ctx.save();
    ctx.translate(shadowOffset.x, shadowOffset.y);
    traceCapsule(ctx, -length * 0.5, -width * 0.5, length, width);
    ctx.fillStyle = isDark ? "rgba(0, 0, 0, 0.38)" : "rgba(0, 0, 0, 0.14)";
    ctx.fill();
    ctx.restore();

    traceCapsule(ctx, -length * 0.5, -width * 0.5, length, width);
    ctx.fillStyle = rgba(rgb, 1.0);
    ctx.fill();
    ctx.strokeStyle = "#ffffff";
    ctx.lineWidth = 1.25 * S;
    ctx.stroke();

    // Forward directional triangle arrow
    const arrowCenterX = 3.9 * S;
    ctx.beginPath();
    ctx.moveTo(arrowCenterX + 1.65 * S, 0);
    ctx.lineTo(arrowCenterX - 1.45 * S, 2.25 * S);
    ctx.lineTo(arrowCenterX - 1.45 * S, -2.25 * S);
    ctx.closePath();
    ctx.fillStyle = "#ffffff";
    ctx.fill();

    // Upright line badge ("1" or "2")
    ctx.save();
    ctx.translate(-2.4 * S, 0);
    ctx.rotate(-trackAngleRad);
    const fontPx = Math.max(9, Math.round(7.6 * S));
    ctx.font = `900 ${fontPx}px ui-rounded, "SF Pro Rounded", -apple-system, BlinkMacSystemFont, sans-serif`;
    ctx.fillStyle = "#ffffff";
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    ctx.fillText(badgeText, 0, 0.5);
    ctx.restore();
  }

  function drawLeadTrain(pxTrack, style, centerPx, direction, rgb, badgeText, S, isDark) {
    if (centerPx < -48 * S || centerPx > pxTrack.totalLength + 48 * S) return;

    if (style === "chevrons") {
      const wakeStart = 1.8 * S;
      const wakeEnd = 16.5 * S;
      const segments = 10;
      ctx.save();
      ctx.lineCap = "round";
      for (let seg = 0; seg < segments; seg++) {
        const f0 = seg / segments;
        const f1 = (seg + 1) / segments;
        const s0 = centerPx - direction * (wakeStart + f0 * (wakeEnd - wakeStart));
        const s1 = centerPx - direction * (wakeStart + f1 * (wakeEnd - wakeStart));
        const p0 = pxTrack.sampleAt(s0).point;
        const p1 = pxTrack.sampleAt(s1).point;
        ctx.beginPath();
        ctx.moveTo(p0.x, p0.y);
        ctx.lineTo(p1.x, p1.y);
        const alpha = (isDark ? 0.58 : 0.44) * (1 - f0);
        ctx.strokeStyle = rgba(rgb, alpha);
        ctx.lineWidth = 3.6 * S * (1 - f0 * 0.25);
        ctx.stroke();
      }
      ctx.restore();
    }

    const pFront = pxTrack.sampleAt(centerPx + direction * (3.5 * S)).point;
    const pBack = pxTrack.sampleAt(centerPx - direction * (3.5 * S)).point;
    const cx = (pFront.x + pBack.x) * 0.5;
    const cy = (pFront.y + pBack.y) * 0.5;
    const angle = Math.atan2(pFront.y - pBack.y, pFront.x - pBack.x);

    const cosA = Math.cos(-angle);
    const sinA = Math.sin(-angle);
    const screenDropY = 1.35 * S;
    const shadowOffset = {
      x: -screenDropY * sinA,
      y: screenDropY * cosA,
    };

    ctx.save();
    ctx.translate(cx, cy);
    ctx.rotate(angle);
    if (style === "aeroN700") {
      drawAeroN700(rgb, shadowOffset, S, isDark);
    } else if (style === "chevrons") {
      drawChevron(rgb, shadowOffset, S, isDark);
    } else {
      drawLinePuck(rgb, badgeText, shadowOffset, angle, S, isDark);
    }
    ctx.restore();
  }

  let cssWidth = 0;
  let cssHeight = 0;
  let dpr = 1;
  let viewportScale = 1;
  let cachedTracks = [];

  const darkQuery = window.matchMedia("(prefers-color-scheme: dark)");
  const reducedMotionQuery = window.matchMedia("(prefers-reduced-motion: reduce)");
  const forcedColorsQuery = window.matchMedia("(forced-colors: active)");

  const STORAGE_KEY = "soundly_backdrop_paused";
  let storedPause = null;
  try {
    storedPause = window.sessionStorage.getItem(STORAGE_KEY);
  } catch {
    storedPause = null;
  }

  let userPaused =
    storedPause !== null ? storedPause === "1" : reducedMotionQuery.matches;
  let elapsedSec = 4.2; // Matches iOS static hero frame (`let elapsed = reduceMotion ? 4.2 : ...`)
  let lastFrameTs = null;
  let rafId = 0;

  function rebuildGeometry() {
    const rect = canvas.getBoundingClientRect();
    const nextW = rect.width > 1 ? rect.width : window.innerWidth;
    const nextH = rect.height > 1 ? rect.height : window.innerHeight;
    const nextDpr = Math.min(window.devicePixelRatio || 1, 2);
    if (
      Math.abs(nextW - cssWidth) < 0.5 &&
      Math.abs(nextH - cssHeight) < 0.5 &&
      nextDpr === dpr &&
      cachedTracks.length > 0
    ) {
      return;
    }
    cssWidth = nextW;
    cssHeight = nextH;
    dpr = nextDpr;
    canvas.width = Math.max(1, Math.round(cssWidth * dpr));
    canvas.height = Math.max(1, Math.round(cssHeight * dpr));
    viewportScale = Math.min(1.28, Math.max(1.0, Math.min(cssWidth, cssHeight) / 720));
    cachedTracks = CORRIDOR_SPECS.map((spec) =>
      buildPixelTrack(spec.normalizedPoints, cssWidth, cssHeight, spec.gauge * viewportScale)
    );
  }

  function renderFrame(elapsed) {
    rebuildGeometry();
    ctx.save();
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, cssWidth, cssHeight);

    if (forcedColorsQuery.matches || cssWidth <= 1 || cssHeight <= 1) {
      ctx.restore();
      return;
    }

    const isDark = darkQuery.matches;

    // 1. Ambient 1 Line & 2 Line radial color washes
    const blueCx = cssWidth * 0.22;
    const blueCy = cssHeight * 0.20;
    const blueR = Math.max(cssWidth, cssHeight) * 0.42;
    const blueGrad = ctx.createRadialGradient(blueCx, blueCy, 4, blueCx, blueCy, blueR);
    blueGrad.addColorStop(0, rgba(LINE2_RGB, isDark ? 0.17 : 0.11));
    blueGrad.addColorStop(1, rgba(LINE2_RGB, 0));
    ctx.fillStyle = blueGrad;
    ctx.fillRect(0, 0, cssWidth, cssHeight);

    const greenCx = cssWidth * 0.80;
    const greenCy = cssHeight * 0.78;
    const greenR = Math.max(cssWidth, cssHeight) * 0.40;
    const greenGrad = ctx.createRadialGradient(greenCx, greenCy, 4, greenCx, greenCy, greenR);
    greenGrad.addColorStop(0, rgba(LINE1_RGB, isDark ? 0.15 : 0.10));
    greenGrad.addColorStop(1, rgba(LINE1_RGB, 0));
    ctx.fillStyle = greenGrad;
    ctx.fillRect(0, 0, cssWidth, cssHeight);

    // 2. Corridors & lead train silhouettes
    for (let i = 0; i < CORRIDOR_SPECS.length; i++) {
      const spec = CORRIDOR_SPECS[i];
      const pxTrack = cachedTracks[i];
      const rgb = spec.isLine1 ? LINE1_RGB : LINE2_RGB;
      const gauge = spec.gauge * viewportScale;
      const tieShift = elapsed * spec.tieFlowSpeed * viewportScale;

      drawDualRailTrack(pxTrack, rgb, gauge, tieShift, isDark);

      const scale = (gauge / 8.2) * 1.35;
      const margin = 95.0 * scale;
      const loopSpan = pxTrack.totalLength + margin * 2.0;
      const badgeText = spec.isLine1 ? "1" : "2";
      const speed = spec.trainSpeed * viewportScale;

      for (const slot of spec.trains) {
        let dist = (elapsed * speed + slot.offsetFraction * loopSpan) % loopSpan;
        if (dist < 0) dist += loopSpan;
        const centerPx =
          spec.direction > 0
            ? dist - margin * 0.5
            : pxTrack.totalLength + margin * 0.5 - dist;

        drawLeadTrain(pxTrack, slot.style, centerPx, spec.direction, rgb, badgeText, scale, isDark);
      }
    }

    ctx.restore();
  }

  function shouldAnimate() {
    return !userPaused && !document.hidden && !forcedColorsQuery.matches;
  }

  function syncToggleUI() {
    if (!toggleBtn || !toggleLabel) return;
    toggleLabel.textContent = userPaused ? "Play background" : "Pause background";
    if (pauseIcon) pauseIcon.hidden = userPaused;
    if (playIcon) playIcon.hidden = !userPaused;
  }

  function tick(ts) {
    rafId = 0;
    if (!shouldAnimate()) {
      lastFrameTs = null;
      return;
    }
    if (lastFrameTs !== null) {
      const dt = Math.min(0.1, Math.max(0, (ts - lastFrameTs) / 1000));
      elapsedSec += dt;
    }
    lastFrameTs = ts;
    renderFrame(elapsedSec);
    rafId = window.requestAnimationFrame(tick);
  }

  function updateLoop() {
    syncToggleUI();
    if (shouldAnimate()) {
      if (!rafId) {
        lastFrameTs = null;
        rafId = window.requestAnimationFrame(tick);
      }
    } else {
      if (rafId) {
        window.cancelAnimationFrame(rafId);
        rafId = 0;
      }
      lastFrameTs = null;
      renderFrame(elapsedSec);
    }
  }

  if (toggleBtn) {
    toggleBtn.addEventListener("click", () => {
      userPaused = !userPaused;
      try {
        window.sessionStorage.setItem(STORAGE_KEY, userPaused ? "1" : "0");
      } catch {
        // Ignore storage restrictions in private browsing modes.
      }
      updateLoop();
    });
  }

  window.addEventListener("resize", () => {
    cachedTracks = [];
    renderFrame(elapsedSec);
  });

  document.addEventListener("visibilitychange", updateLoop);
  darkQuery.addEventListener("change", () => renderFrame(elapsedSec));
  forcedColorsQuery.addEventListener("change", updateLoop);
  reducedMotionQuery.addEventListener("change", (e) => {
    userPaused = e.matches;
    updateLoop();
  });

  updateLoop();
})();
