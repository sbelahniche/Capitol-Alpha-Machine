// Native export only. During holds, wake near the next visible change
// instead of keeping WebKit's display link running for a stationary image.
function frameKey(s) {
  if (s.mode === 'scan') return 'scan:' + s.k + ':' + floor((s.t - s.d.on) / quantum);
  if (s.mode === 'solo' || s.mode === 'peaks') return s.mode + s.k;
  if (s.mode === 'archive') return min(batches.length - 1, floor((s.t - overview) / burst));
  return s.mode;
}

function nextChange(t, b) {
  if (t < scanStart) return scanStart;
  if (t < scanEnd) {
    const d = b.days.find(day => day.off > t);
    const tick = floor((t - d.on) / quantum) + 1;
    const step = progress(t, d.on, d.span, d.n);
    return min(d.off, d.on + tick * quantum,
               step < d.n ? d.on + step * d.span / d.n : d.off);
  }
  if (t < soloStart) return soloStart;
  if (t < peaksStart) {
    const step = progress(t, soloStart, soloSpan, b.solo.n);
    return step < b.solo.n ? soloStart + step * soloSpan / b.solo.n : peaksStart;
  }
  if (t < release) {
    for (let i = 0; i < b.peaks.length; i++) {
      const start = peaksStart + i * peakBeat, n = b.peaks[i].n;
      if (t < start) return start;
      const step = progress(t, start, 1, n);
      if (step < n) return start + step / n;
    }
    return release;
  }
  if (t < overview) return overview;
  const count = 1 + floor((t - overview) / burst);
  return count < batches.length ? overview + count * burst : cycle;
}

function scheduleNextFrame(now) {
  const t = elapsed % cycle;
  // Leave one display interval to align the next draw to vertical sync.
  const delay = (nextChange(t, current()) - t) * 1000 - (performance.now() - now) - 17;
  if (delay > 16) {
    frameId = setTimeout(() => { frameId = requestAnimationFrame(animate); }, delay);
  } else {
    frameId = requestAnimationFrame(animate);
  }
}
