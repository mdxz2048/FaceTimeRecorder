(() => {
  const $ = (sel, root = document) => root.querySelector(sel);
  const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];

  // decorative waveforms
  $$('[data-wave]').forEach((el) => {
    const count = Number(el.dataset.wave) || 24;
    for (let i = 0; i < count; i += 1) {
      const bar = document.createElement('i');
      const h = 22 + Math.abs(Math.sin(i * 1.63)) * 62;
      bar.style.height = `${h.toFixed(0)}%`;
      el.append(bar);
    }
  });

  const buttons = $$('[data-download]');
  const setText = (key, value) => {
    $$(`[data-rel="${key}"]`).forEach((el) => { el.textContent = value; });
  };

  const formatSize = (bytes) => {
    if (!bytes) return '—';
    const mb = bytes / 1024 / 1024;
    return `${mb >= 100 ? mb.toFixed(0) : mb.toFixed(1)} MB`;
  };

  fetch('release.json', { cache: 'no-cache' })
    .then((res) => {
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      return res.json();
    })
    .then((rel) => {
      setText('version', rel.build ? `${rel.version} (${rel.build})` : rel.version || '—');
      setText('size', formatSize(rel.bytes));
      setText('minmacos', rel.min_macos || '15.0');
      setText('arch', rel.arch === 'arm64' ? 'Apple Silicon'
        : rel.arch === 'universal' ? 'Universal' : rel.arch || 'Universal');
      setText('sha', rel.sha256 || '—');
      setText('date', rel.date || '—');
      const updateStatus = $('[data-update-status]');
      if (updateStatus) updateStatus.textContent = rel.auto_update
        ? '支持应用内升级：发现新版会提示，确认后替换现有应用。'
        : '自动更新版本准备中。当前下载为旧版，首次迁移需要手动安装一次。';


      const available = rel.available !== false && rel.file;
      for (const btn of buttons) {
        if (!available) continue;
        btn.href = `downloads/${rel.file}`;
        btn.removeAttribute('aria-disabled');
        if (rel.bytes) btn.title = `${rel.file} · ${formatSize(rel.bytes)}`;
      }
    })
    .catch(() => {
      for (const btn of buttons) {
        btn.textContent = '安装包准备中';
        btn.setAttribute('aria-disabled', 'true');
      }
    });

  $$('[data-copy]').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const sha = $('[data-rel="sha"]')?.textContent?.trim();
      if (!sha || sha === '—') return;
      try {
        await navigator.clipboard.writeText(sha);
        const old = btn.textContent;
        btn.textContent = '已复制';
        setTimeout(() => { btn.textContent = old; }, 1600);
      } catch {
        btn.textContent = '复制失败';
      }
    });
  });
})();
