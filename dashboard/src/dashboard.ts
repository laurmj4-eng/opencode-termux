export const DASHBOARD_HTML = `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>OpenCode Key Dashboard</title>
  <style>
    * { margin: 0; padding: 0; box-sizing: border-box; }
    body {
      font-family: 'JetBrains Mono', 'Fira Code', monospace;
      background: #0a0a0f;
      color: #e0e0e0;
      min-height: 100vh;
    }
    .container { max-width: 1200px; margin: 0 auto; padding: 20px; }
    header {
      display: flex; justify-content: space-between; align-items: center;
      padding: 20px 0; border-bottom: 1px solid #1a1a2e; margin-bottom: 20px;
    }
    h1 { font-size: 1.5rem; color: #00ff88; display: flex; align-items: center; gap: 10px; }
    .status-bar { display: flex; gap: 20px; align-items: center; }
    .status-item { display: flex; align-items: center; gap: 6px; font-size: 0.85rem; }
    .status-dot {
      width: 8px; height: 8px; border-radius: 50%;
      background: #00ff88; animation: pulse 2s infinite;
    }
    .status-dot.warning { background: #ffaa00; }
    .status-dot.error { background: #ff4444; }
    @keyframes pulse { 0%, 100% { opacity: 1; } 50% { opacity: 0.5; } }
    .stats-grid { display: grid; grid-template-columns: repeat(4, 1fr); gap: 15px; margin-bottom: 20px; }
    .stat-card {
      background: #12121a; border: 1px solid #1a1a2e; border-radius: 8px; padding: 15px;
    }
    .stat-card .label {
      font-size: 0.75rem; color: #666; text-transform: uppercase; letter-spacing: 1px;
    }
    .stat-card .value { font-size: 1.8rem; font-weight: bold; color: #00ff88; margin-top: 5px; }
    .stat-card .value.warning { color: #ffaa00; }
    .stat-card .value.error { color: #ff4444; }
    .keys-section {
      background: #12121a; border: 1px solid #1a1a2e; border-radius: 8px; padding: 20px;
    }
    .keys-header {
      display: flex; justify-content: space-between; align-items: center; margin-bottom: 15px;
    }
    .keys-header h2 { font-size: 1.1rem; color: #fff; }
    .btn {
      padding: 8px 16px; border: none; border-radius: 6px; cursor: pointer;
      font-family: inherit; font-size: 0.85rem; transition: all 0.2s;
    }
    .btn-primary { background: #00ff88; color: #000; }
    .btn-primary:hover { background: #00cc6a; transform: translateY(-1px); }
    .btn-secondary { background: #1a1a2e; color: #e0e0e0; border: 1px solid #2a2a3e; }
    .btn-secondary:hover { background: #2a2a3e; }
    .btn-danger { background: #ff4444; color: #fff; }
    .btn-danger:hover { background: #cc3333; }
    .btn-sm { padding: 5px 10px; font-size: 0.75rem; }
    .keys-list { display: flex; flex-direction: column; gap: 10px; }
    .key-card {
      display: grid; grid-template-columns: auto 1fr auto auto; gap: 15px;
      align-items: center; padding: 12px 15px; background: #0a0a0f;
      border: 1px solid #1a1a2e; border-radius: 6px; transition: all 0.2s;
    }
    .key-card:hover { border-color: #00ff88; }
    .key-card.active { border-color: #00ff88; background: #0a1a0f; }
    .key-card.disabled { opacity: 0.5; }
    .key-index {
      width: 30px; height: 30px; display: flex; align-items: center; justify-content: center;
      background: #1a1a2e; border-radius: 50%; font-size: 0.8rem; color: #00ff88;
    }
    .key-card.active .key-index { background: #00ff88; color: #000; }
    .key-info { display: flex; flex-direction: column; gap: 3px; }
    .key-email { font-size: 0.9rem; color: #fff; }
    .key-masked { font-size: 0.75rem; color: #666; font-family: monospace; }
    .key-meta { display: flex; gap: 10px; font-size: 0.7rem; color: #555; }
    .key-actions { display: flex; gap: 8px; }
    .latency { font-size: 0.75rem; color: #00ff88; }
    .latency.slow { color: #ffaa00; }
    .latency.dead { color: #ff4444; }
    .toast {
      position: fixed; bottom: 20px; right: 20px; padding: 12px 20px;
      background: #00ff88; color: #000; border-radius: 6px; font-size: 0.85rem;
      transform: translateY(100px); opacity: 0; transition: all 0.3s;
    }
    .toast.show { transform: translateY(0); opacity: 1; }
    .toast.error { background: #ff4444; color: #fff; }
    .modal-overlay {
      position: fixed; top: 0; left: 0; right: 0; bottom: 0;
      background: rgba(0,0,0,0.8); display: none; align-items: center; justify-content: center;
    }
    .modal-overlay.show { display: flex; }
    .modal {
      background: #12121a; border: 1px solid #1a1a2e; border-radius: 8px;
      padding: 25px; width: 400px;
    }
    .modal h3 { color: #fff; margin-bottom: 15px; }
    .modal input {
      width: 100%; padding: 10px; background: #0a0a0f; border: 1px solid #1a1a2e;
      border-radius: 6px; color: #fff; font-family: inherit; margin-bottom: 15px;
    }
    .modal-actions { display: flex; gap: 10px; justify-content: flex-end; }
  </style>
</head>
<body>
  <div class="container">
    <header>
      <h1><span class="icon">&#x1f511;</span> OpenCode Keys</h1>
      <div class="status-bar">
        <div class="status-item">
          <div class="status-dot" id="statusDot"></div>
          <span id="statusText">Loading...</span>
        </div>
      </div>
    </header>

    <div class="stats-grid">
      <div class="stat-card">
        <div class="label">Total Keys</div>
        <div class="value" id="totalKeys">-</div>
      </div>
      <div class="stat-card">
        <div class="label">Active</div>
        <div class="value" id="activeKeys">-</div>
      </div>
      <div class="stat-card">
        <div class="label">Selected</div>
        <div class="value" id="selectedKey">-</div>
      </div>
      <div class="stat-card">
        <div class="label">Avg Latency</div>
        <div class="value" id="avgLatency">-</div>
      </div>
    </div>

    <div class="keys-section">
      <div class="keys-header">
        <h2>API Keys</h2>
        <div style="display: flex; gap: 10px;">
          <button class="btn btn-secondary" onclick="refreshKeys()">Refresh</button>
          <button class="btn btn-primary" onclick="showAddModal()">+ Add Key</button>
        </div>
      </div>
      <div class="keys-list" id="keysList"></div>
    </div>
  </div>

  <div class="toast" id="toast"></div>

  <div class="modal-overlay" id="addModal">
    <div class="modal">
      <h3>Add New Key</h3>
      <input type="email" id="newEmail" placeholder="Email" />
      <input type="text" id="newApiKey" placeholder="API Key (sk-...)" />
      <div class="modal-actions">
        <button class="btn btn-secondary" onclick="hideAddModal()">Cancel</button>
        <button class="btn btn-primary" onclick="addKey()">Add</button>
      </div>
    </div>
  </div>

  <script>
    let data = null;

    async function loadData() {
      const res = await fetch('/api/accounts');
      data = await res.json();
      render();
    }

    function render() {
      if (!data) return;
      const { accounts, activeIndex } = data;
      const enabled = accounts.filter(a => a.enabled);

      document.getElementById('totalKeys').textContent = accounts.length;
      document.getElementById('activeKeys').textContent = enabled.length;
      document.getElementById('selectedKey').textContent = activeIndex + 1;

      const latencies = accounts.filter(a => a.quota?.latency).map(a => a.quota.latency);
      const avg = latencies.length ? Math.round(latencies.reduce((a,b) => a+b, 0) / latencies.length) : 0;
      document.getElementById('avgLatency').textContent = avg + 'ms';

      const statusDot = document.getElementById('statusDot');
      const statusText = document.getElementById('statusText');
      const activeAccount = accounts[activeIndex];
      if (activeAccount?.quota?.status === 'online') {
        statusDot.className = 'status-dot';
        statusText.textContent = 'Online';
      } else {
        statusDot.className = 'status-dot error';
        statusText.textContent = 'Offline';
      }

      const list = document.getElementById('keysList');
      list.innerHTML = accounts.map((acc, i) => {
        const isActive = i === activeIndex;
        const latencyClass = !acc.quota?.latency ? '' : acc.quota.latency > 1000 ? 'dead' : acc.quota.latency > 500 ? 'slow' : '';
        return '<div class="key-card ' + (isActive ? 'active' : '') + (!acc.enabled ? ' disabled' : '') + '">' +
          '<div class="key-index">' + (i + 1) + '</div>' +
          '<div class="key-info">' +
            '<div class="key-email">' + acc.email + '</div>' +
            '<div class="key-masked">' + acc.apiKey.slice(0,8) + '...' + acc.apiKey.slice(-4) + '</div>' +
            '<div class="key-meta">' +
              '<span>' + (acc.quota?.modelsCount || 0) + ' models</span>' +
              '<span class="latency ' + latencyClass + '">' + (acc.quota?.latency || '-') + 'ms</span>' +
            '</div>' +
          '</div>' +
          '<div class="key-actions">' +
            (isActive ? '' : '<button class="btn btn-primary btn-sm" onclick="selectKey(' + i + ')">Select</button>') +
            '<button class="btn btn-secondary btn-sm" onclick="testKey(' + i + ')">Test</button>' +
            '<button class="btn btn-secondary btn-sm" onclick="toggleKey(' + i + ')">' + (acc.enabled ? 'Disable' : 'Enable') + '</button>' +
            (isActive ? '' : '<button class="btn btn-danger btn-sm" onclick="removeKey(' + i + ')">Remove</button>') +
          '</div>' +
        '</div>';
      }).join('');
    }

    async function selectKey(index) {
      await fetch('/api/select/' + index, { method: 'POST' });
      showToast('Key selected');
      loadData();
    }

    async function testKey(index) {
      showToast('Testing key...');
      const res = await fetch('/api/test/' + index, { method: 'POST' });
      const result = await res.json();
      if (result.ok) {
        showToast('Key works! Latency: ' + result.latency + 'ms');
      } else {
        showToast('Key failed: ' + result.error, true);
      }
    }

    async function toggleKey(index) {
      await fetch('/api/toggle/' + index, { method: 'POST' });
      showToast('Key toggled');
      loadData();
    }

    async function removeKey(index) {
      if (!confirm('Remove this key?')) return;
      await fetch('/api/remove/' + index, { method: 'DELETE' });
      showToast('Key removed');
      loadData();
    }

    function showAddModal() {
      document.getElementById('addModal').classList.add('show');
    }

    function hideAddModal() {
      document.getElementById('addModal').classList.remove('show');
    }

    async function addKey() {
      const email = document.getElementById('newEmail').value;
      const apiKey = document.getElementById('newApiKey').value;
      if (!email || !apiKey) return showToast('Fill all fields', true);
      await fetch('/api/add', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email, apiKey })
      });
      hideAddModal();
      showToast('Key added');
      loadData();
    }

    function refreshKeys() {
      showToast('Refreshing...');
      loadData();
    }

    function showToast(msg, isError) {
      const t = document.getElementById('toast');
      t.textContent = msg;
      t.className = 'toast show' + (isError ? ' error' : '');
      setTimeout(() => t.className = 'toast', 3000);
    }

    loadData();
    setInterval(loadData, 30000);
  </script>
</body>
</html>`
