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
    .then((published) => {
      // Keep the manual test build independent of the signed Sparkle feed.
      // A newer public build automatically takes precedence.
      const test = {
        version: '1.4.2', build: '10', min_macos: '15.0', arch: 'universal',
        file: 'FaceTimeRecorder-1.4.2-10-test.zip', bytes: 3392859,
        sha256: 'db84fe2db79d0a945ffd79e3e055013f21563824ff258a9d250fbcebd8ee5b65',
      };
      const manual = Number(published.build) < Number(test.build);
      const rel = manual ? test : published;
      setText('version', rel.build ? `${rel.version} (${rel.build})` : rel.version || '—');
      setText('size', formatSize(rel.bytes));
      setText('minmacos', rel.min_macos || '15.0');
      setText('arch', rel.arch === 'arm64' ? 'Apple Silicon'
        : rel.arch === 'universal' ? '支持 Apple Silicon 和 Intel' : rel.arch || '—');
      setText('sha', rel.sha256 || '—');
      setText('date', rel.date || '—');
      $('[data-signing]').hidden = !manual;
      $('[data-test-note]').hidden = !manual;
      $('[data-previous]').hidden = !manual;
      $('[data-preview-info]').hidden = !manual;
      if (manual) {
        $('[data-update-status]').textContent = '仅供手动安装。测试版未经 Apple 公证，macOS 可能阻止启动。';
        $('[data-update-status]').classList.add('test-warning');
      } else {
        $('[data-preview-label]').textContent = '1.4.2 · 新功能';
        $('[data-update-status]').textContent = rel.auto_update
          ? '自动检查新版，确认后才安装。'
          : '请下载并手动安装此版本。';
      }

      const available = rel.available !== false && rel.file;
      for (const btn of buttons) {
        if (!available) { btn.textContent = '安装包准备中'; continue; }
        if (manual) btn.textContent = '下载 1.4.2 测试版';
        btn.href = `downloads/${rel.file}`;
        btn.removeAttribute('aria-disabled');
        if (rel.bytes) btn.title = `${rel.file} · ${formatSize(rel.bytes)}`;
      }
    })
    .catch(() => {
      $('[data-update-status]').textContent = '暂时无法读取下载信息，请稍后刷新页面。';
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
