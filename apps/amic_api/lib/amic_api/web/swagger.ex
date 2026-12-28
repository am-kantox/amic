defmodule AmicApi.Web.Swagger do
  @moduledoc """
  Self-contained interactive Swagger / OpenAPI 3.0.3 explorer served at `/swagger`.

  Follows Amic's zero-CDN, zero-build-step philosophy: loads `/openapi.json`
  from the running node and provides tag navigation, full-text filtering,
  schema resolution, copyable `curl` commands, and live "Try it out" request
  execution in the browser.
  """

  alias AmicApi.Web.Meta

  @doc """
  Render the interactive Swagger UI HTML document.
  """
  @spec html() :: String.t()
  def html do
    origin = Meta.public_origin()

    meta_tags =
      Meta.tags(
        "Amic API Swagger Explorer",
        "/swagger",
        description:
          "Interactive OpenAPI 3.0.3 Swagger explorer for Amic's HTTP and ActivityPub API."
      )

    """
    <!DOCTYPE html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <title>Swagger &middot; Amic API</title>
      #{meta_tags}
      <link rel="icon" type="image/x-icon" href="/static/favicon.ico">
      <style>#{css()}</style>
    </head>
    <body>
      <header class="topbar">
        <div class="brand">
          <a href="/" class="logo">amic</a>
          <span class="badge">OpenAPI 3.0.3</span>
        </div>
        <nav class="topnav">
          <a href="/">Graph</a>
          <a href="/docs">Docs</a>
          <a href="/docs/http-api">HTTP Guide</a>
          <a href="/openapi.json" target="_blank" rel="noopener">openapi.json</a>
        </nav>
      </header>

      <div class="layout">
        <aside class="sidebar">
          <div class="search-box">
            <input id="filter" type="search" placeholder="Filter endpoints or schemas..." autocomplete="off">
          </div>
          <div class="auth-box">
            <div class="box-title">Try-it-out Auth</div>
            <label>X-CSRF-Token
              <input id="csrfInput" type="text" placeholder="Optional CSRF token">
            </label>
            <label>Signature header
              <input id="sigInput" type="text" placeholder="Optional HTTP Signature">
            </label>
            <label>Accept header
              <input id="acceptInput" type="text" value="application/activity+json">
            </label>
          </div>
          <div id="tagNav" class="tag-nav"></div>
        </aside>

        <main class="content">
          <section id="overview" class="hero">
            <h1 id="apiTitle">Amic HTTP &amp; ActivityPub API</h1>
            <p class="meta-line">
              Server: <code id="serverUrl">#{escape_html(origin)}</code>
              &middot; Spec: <a href="/openapi.json"><code>/openapi.json</code></a>
              &middot; <button id="downloadBtn" class="btn-sm" type="button">Download JSON</button>
            </p>
            <div id="apiDesc" class="markdown"></div>
          </section>

          <section id="endpoints"></section>

          <section id="schemasSection" class="schemas-section">
            <h2>Schemas</h2>
            <div id="schemas"></div>
          </section>
        </main>
      </div>

      <script>#{js()}</script>
    </body>
    </html>
    """
  end

  defp escape_html(str) do
    str
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
  end

  defp css do
    """
    :root {
      --bg: #0b0e14;
      --surface: #121722;
      --surface-2: #182030;
      --border: #263147;
      --text: #e6edf7;
      --muted: #93a4be;
      --accent: #6cb6ff;
      --get: #3fb950;
      --post: #58a6ff;
      --patch: #d29922;
      --delete: #f85149;
      --mono: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
      --sans: system-ui, -apple-system, Segoe UI, Roboto, sans-serif;
    }
    * { box-sizing: border-box; }
    body { margin: 0; background: var(--bg); color: var(--text); font-family: var(--sans); line-height: 1.5; }
    a { color: var(--accent); text-decoration: none; }
    a:hover { text-decoration: underline; }
    code, pre { font-family: var(--mono); }
    .topbar {
      position: sticky; top: 0; z-index: 20; display: flex; justify-content: space-between;
      align-items: center; padding: 12px 20px; background: var(--surface);
      border-bottom: 1px solid var(--border);
    }
    .brand { display: flex; align-items: center; gap: 10px; }
    .logo { font-weight: 700; font-size: 1.1rem; color: var(--text); letter-spacing: 0.02em; }
    .badge {
      font-size: 0.72rem; padding: 2px 8px; border-radius: 999px;
      background: rgba(108,182,255,0.15); color: var(--accent); border: 1px solid rgba(108,182,255,0.35);
    }
    .topnav { display: flex; gap: 16px; font-size: 0.9rem; }
    .layout { display: grid; grid-template-columns: 280px 1fr; min-height: calc(100vh - 53px); }
    .sidebar {
      border-right: 1px solid var(--border); padding: 16px; background: var(--surface);
      position: sticky; top: 53px; height: calc(100vh - 53px); overflow-y: auto;
    }
    .search-box input, .auth-box input, .param-input, .body-input {
      width: 100%; background: var(--bg); color: var(--text); border: 1px solid var(--border);
      border-radius: 6px; padding: 7px 9px; font-size: 0.85rem; font-family: var(--mono);
    }
    .auth-box {
      margin-top: 14px; padding: 10px; border: 1px solid var(--border);
      border-radius: 8px; background: var(--surface-2);
    }
    .box-title { font-size: 0.75rem; text-transform: uppercase; letter-spacing: 0.06em; color: var(--muted); margin-bottom: 8px; }
    .auth-box label { display: block; font-size: 0.78rem; color: var(--muted); margin-bottom: 8px; }
    .auth-box label input { margin-top: 4px; }
    .tag-nav { margin-top: 14px; display: flex; flex-direction: column; gap: 4px; }
    .tag-nav a {
      padding: 6px 8px; border-radius: 6px; color: var(--muted); font-size: 0.86rem;
      display: flex; justify-content: space-between;
    }
    .tag-nav a:hover { background: var(--surface-2); color: var(--text); text-decoration: none; }
    .content { padding: 24px 32px 64px; max-width: 1080px; }
    .hero { margin-bottom: 28px; padding-bottom: 20px; border-bottom: 1px solid var(--border); }
    .hero h1 { margin: 0 0 8px; font-size: 1.75rem; }
    .meta-line { color: var(--muted); font-size: 0.9rem; margin: 0 0 14px; }
    .markdown { color: var(--muted); font-size: 0.92rem; }
    .markdown h3 { color: var(--text); margin: 16px 0 6px; font-size: 1rem; }
    .markdown pre {
      background: var(--surface); border: 1px solid var(--border); padding: 10px 12px;
      border-radius: 8px; overflow-x: auto; color: var(--text); font-size: 0.82rem;
    }
    .tag-group { margin-bottom: 28px; }
    .tag-header { margin: 0 0 4px; font-size: 1.2rem; }
    .tag-desc { margin: 0 0 12px; color: var(--muted); font-size: 0.88rem; }
    .op-card {
      border: 1px solid var(--border); border-radius: 8px; margin-bottom: 10px;
      background: var(--surface); overflow: hidden;
    }
    .op-summary {
      width: 100%; background: none; border: none; color: var(--text); cursor: pointer;
      display: flex; align-items: center; gap: 12px; padding: 11px 14px; text-align: left;
      font-family: var(--sans);
    }
    .op-summary:hover { background: var(--surface-2); }
    .method {
      font-family: var(--mono); font-size: 0.75rem; font-weight: 700; text-transform: uppercase;
      padding: 3px 8px; border-radius: 5px; min-width: 62px; text-align: center;
    }
    .m-get { background: rgba(63,185,80,0.16); color: var(--get); border: 1px solid rgba(63,185,80,0.4); }
    .m-post { background: rgba(88,166,255,0.16); color: var(--post); border: 1px solid rgba(88,166,255,0.4); }
    .m-patch { background: rgba(210,153,34,0.16); color: var(--patch); border: 1px solid rgba(210,153,34,0.4); }
    .m-delete { background: rgba(248,81,73,0.16); color: var(--delete); border: 1px solid rgba(248,81,73,0.4); }
    .op-path { font-family: var(--mono); font-size: 0.9rem; font-weight: 600; }
    .op-text { color: var(--muted); font-size: 0.86rem; margin-left: auto; }
    .op-body { display: none; padding: 14px 16px 18px; border-top: 1px solid var(--border); background: #0e131d; }
    .op-card.open .op-body { display: block; }
    .op-desc { color: var(--muted); font-size: 0.88rem; white-space: pre-wrap; margin: 0 0 14px; }
    .sec-badges { display: flex; flex-wrap: wrap; gap: 6px; margin-bottom: 12px; }
    .sec-badge {
      font-size: 0.74rem; padding: 2px 8px; border-radius: 999px;
      border: 1px solid var(--border); color: var(--muted); background: var(--surface);
    }
    .subhead { font-size: 0.78rem; text-transform: uppercase; letter-spacing: 0.06em; color: var(--muted); margin: 14px 0 6px; }
    .param-row { display: grid; grid-template-columns: 180px 1fr; gap: 10px; align-items: center; margin-bottom: 8px; }
    .param-name { font-family: var(--mono); font-size: 0.84rem; }
    .req { color: var(--delete); }
    .body-input { min-height: 120px; resize: vertical; }
    .actions { display: flex; gap: 8px; margin-top: 10px; align-items: center; }
    .btn, .btn-sm {
      background: var(--accent); color: #08111e; border: none; border-radius: 6px;
      padding: 7px 14px; font-weight: 600; cursor: pointer; font-size: 0.84rem;
    }
    .btn-sm { padding: 3px 9px; font-size: 0.78rem; }
    .btn-ghost {
      background: var(--surface-2); color: var(--text); border: 1px solid var(--border);
      border-radius: 6px; padding: 7px 12px; cursor: pointer; font-size: 0.82rem;
    }
    .resp-box {
      margin-top: 12px; border: 1px solid var(--border); border-radius: 6px;
      background: var(--bg); padding: 10px 12px; font-size: 0.8rem; overflow-x: auto;
      white-space: pre-wrap; max-height: 360px;
    }
    .resp-table { width: 100%; border-collapse: collapse; font-size: 0.84rem; margin-top: 6px; }
    .resp-table th, .resp-table td {
      border-bottom: 1px solid var(--border); padding: 6px 8px; text-align: left; vertical-align: top;
    }
    .resp-table th { color: var(--muted); font-weight: 600; }
    .schema-card {
      border: 1px solid var(--border); border-radius: 8px; margin-bottom: 8px; background: var(--surface);
    }
    .schema-card summary {
      padding: 9px 14px; cursor: pointer; font-family: var(--mono); font-size: 0.88rem; font-weight: 600;
    }
    .schema-card pre {
      margin: 0; padding: 12px 14px; border-top: 1px solid var(--border);
      background: #0e131d; overflow-x: auto; font-size: 0.8rem;
    }
    @media (max-width: 860px) {
      .layout { grid-template-columns: 1fr; }
      .sidebar { position: static; height: auto; border-right: none; border-bottom: 1px solid var(--border); }
      .content { padding: 18px; }
      .param-row { grid-template-columns: 1fr; }
    }
    """
  end

  defp js do
    """
    (async function () {
      const res = await fetch('/openapi.json', { credentials: 'same-origin' });
      if (!res.ok) {
        document.getElementById('apiDesc').innerHTML =
          res.status === 401
            ? 'Sign in required. <a href="/login?return_to=/swagger">Sign in</a> to view the OpenAPI specification.'
            : 'Could not load OpenAPI specification (HTTP ' + res.status + ').';
        return;
      }
      const spec = await res.json();
      const baseUrl = (spec.servers && spec.servers[0] && spec.servers[0].url) || window.location.origin;

      document.getElementById('apiTitle').textContent = spec.info.title + ' v' + spec.info.version;
      document.getElementById('serverUrl').textContent = baseUrl;
      document.getElementById('apiDesc').innerHTML = renderMiniMarkdown(spec.info.description || '');

      document.getElementById('downloadBtn').addEventListener('click', () => {
        const blob = new Blob([JSON.stringify(spec, null, 2)], { type: 'application/json' });
        const a = document.createElement('a');
        a.href = URL.createObjectURL(blob);
        a.download = 'amic-openapi.json';
        a.click();
      });

      function resolveRef(obj) {
        if (!obj || typeof obj !== 'object') return obj;
        if (obj.$ref && obj.$ref.startsWith('#/')) {
          const parts = obj.$ref.slice(2).split('/');
          let cur = spec;
          for (const p of parts) cur = cur && cur[p];
          return cur || obj;
        }
        return obj;
      }

      function exampleFromSchema(schema, depth = 0) {
        if (!schema || depth > 4) return {};
        const s = resolveRef(schema);
        if (s.example !== undefined) return s.example;
        if (s.type === 'object' || s.properties) {
          const out = {};
          for (const [k, v] of Object.entries(s.properties || {})) {
            out[k] = exampleFromSchema(v, depth + 1);
          }
          return out;
        }
        if (s.type === 'array') return [exampleFromSchema(s.items, depth + 1)];
        if (s.enum && s.enum.length) return s.enum[0];
        if (s.type === 'boolean') return true;
        if (s.type === 'integer' || s.type === 'number') return 10;
        return '';
      }

      function escapeHtml(str) {
        return String(str).replace(/[&<>"]/g, c => ({ '&':'&amp;', '<':'&lt;', '>':'&gt;', '"':'&quot;' }[c]));
      }

      function renderMiniMarkdown(md) {
        return md
          .replace(/```json\\n([\\s\\S]*?)```/g, (_, code) => '<pre>' + escapeHtml(code) + '</pre>')
          .replace(/^### (.*)$/gm, '<h3>$1</h3>')
          .replace(/`([^`]+)`/g, '<code>$1</code>')
          .replace(/\\*\\*([^*]+)\\*\\*/g, '<strong>$1</strong>')
          .replace(/\\n\\n/g, '<br><br>');
      }

      const byTag = new Map();
      for (const t of (spec.tags || [])) byTag.set(t.name, { desc: t.description || '', ops: [] });
      for (const [path, methods] of Object.entries(spec.paths || {})) {
        for (const [method, op] of Object.entries(methods)) {
          const tag = (op.tags && op.tags[0]) || 'Other';
          if (!byTag.has(tag)) byTag.set(tag, { desc: '', ops: [] });
          byTag.get(tag).ops.push({ path, method: method.toLowerCase(), op });
        }
      }

      const tagNav = document.getElementById('tagNav');
      const endpointsEl = document.getElementById('endpoints');
      const schemasEl = document.getElementById('schemas');

      function renderAll(query = '') {
        const q = query.trim().toLowerCase();
        tagNav.innerHTML = '';
        endpointsEl.innerHTML = '';

        for (const [tag, group] of byTag.entries()) {
          const ops = group.ops.filter(({ path, method, op }) => {
            if (!q) return true;
            return (
              path.toLowerCase().includes(q) ||
              method.includes(q) ||
              tag.toLowerCase().includes(q) ||
              (op.summary || '').toLowerCase().includes(q) ||
              (op.operationId || '').toLowerCase().includes(q)
            );
          });
          if (!ops.length) continue;

          const slug = 'tag-' + tag.toLowerCase().replace(/[^a-z0-9]+/g, '-');
          const navLink = document.createElement('a');
          navLink.href = '#' + slug;
          navLink.innerHTML = '<span>' + escapeHtml(tag) + '</span><span>' + ops.length + '</span>';
          tagNav.appendChild(navLink);

          const section = document.createElement('div');
          section.className = 'tag-group';
          section.id = slug;
          section.innerHTML = '<h2 class="tag-header">' + escapeHtml(tag) + '</h2>' +
            '<p class="tag-desc">' + escapeHtml(group.desc) + '</p>';

          for (const item of ops) section.appendChild(buildOpCard(item));
          endpointsEl.appendChild(section);
        }

        schemasEl.innerHTML = '';
        for (const [name, schema] of Object.entries((spec.components && spec.components.schemas) || {})) {
          if (q && !name.toLowerCase().includes(q)) continue;
          const details = document.createElement('details');
          details.className = 'schema-card';
          details.innerHTML = '<summary>' + escapeHtml(name) + '</summary>' +
            '<pre>' + escapeHtml(JSON.stringify(schema, null, 2)) + '</pre>';
          schemasEl.appendChild(details);
        }
      }

      function buildOpCard({ path, method, op }) {
        const card = document.createElement('div');
        card.className = 'op-card';

        const header = document.createElement('button');
        header.type = 'button';
        header.className = 'op-summary';
        header.innerHTML =
          '<span class="method m-' + method + '">' + method + '</span>' +
          '<span class="op-path">' + escapeHtml(path) + '</span>' +
          '<span class="op-text">' + escapeHtml(op.summary || '') + '</span>';
        header.addEventListener('click', () => card.classList.toggle('open'));

        const body = document.createElement('div');
        body.className = 'op-body';

        if (op.security && op.security.length) {
          const badges = document.createElement('div');
          badges.className = 'sec-badges';
          for (const s of op.security) {
            const keys = Object.keys(s);
            const label = keys.length ? keys.join(' + ') : 'Public (no auth)';
            const b = document.createElement('span');
            b.className = 'sec-badge';
            b.textContent = label;
            badges.appendChild(b);
          }
          body.appendChild(badges);
        }

        if (op.description) {
          const desc = document.createElement('p');
          desc.className = 'op-desc';
          desc.textContent = op.description;
          body.appendChild(desc);
        }

        const params = (op.parameters || []).map(resolveRef);
        const paramInputs = [];
        if (params.length) {
          const h = document.createElement('div');
          h.className = 'subhead';
          h.textContent = 'Parameters';
          body.appendChild(h);

          for (const p of params) {
            const row = document.createElement('div');
            row.className = 'param-row';
            const label = document.createElement('div');
            label.className = 'param-name';
            label.innerHTML = escapeHtml(p.name) + ' <small>(' + escapeHtml(p.in) + ')</small>' +
              (p.required ? ' <span class="req">*</span>' : '');
            const input = document.createElement('input');
            input.className = 'param-input';
            input.placeholder = p.description || p.name;
            if (p.example !== undefined) input.value = String(p.example);
            paramInputs.push({ param: p, input });
            row.appendChild(label);
            row.appendChild(input);
            body.appendChild(row);
          }
        }

        let bodyTextarea = null;
        if (op.requestBody) {
          const h = document.createElement('div');
          h.className = 'subhead';
          h.textContent = 'Request Body (JSON)';
          body.appendChild(h);

          const content = op.requestBody.content || {};
          const media = content['application/activity+json'] || content['application/json'] || Object.values(content)[0];
          const sample = (media && media.example) || (media && media.examples && Object.values(media.examples)[0].value) ||
            (media && exampleFromSchema(media.schema)) || {};

          bodyTextarea = document.createElement('textarea');
          bodyTextarea.className = 'body-input';
          bodyTextarea.value = JSON.stringify(sample, null, 2);
          body.appendChild(bodyTextarea);
        }

        const actions = document.createElement('div');
        actions.className = 'actions';
        const runBtn = document.createElement('button');
        runBtn.type = 'button';
        runBtn.className = 'btn';
        runBtn.textContent = 'Try it out';
        const curlBtn = document.createElement('button');
        curlBtn.type = 'button';
        curlBtn.className = 'btn-ghost';
        curlBtn.textContent = 'Copy curl';
        actions.appendChild(runBtn);
        actions.appendChild(curlBtn);
        body.appendChild(actions);

        const respOut = document.createElement('pre');
        respOut.className = 'resp-box';
        respOut.style.display = 'none';
        body.appendChild(respOut);

        function buildRequest() {
          let resolvedPath = path;
          const query = new URLSearchParams();
          for (const { param, input } of paramInputs) {
            const val = input.value.trim();
            if (param.in === 'path') {
              resolvedPath = resolvedPath.replace('{' + param.name + '}', val);
            } else if (param.in === 'query' && val !== '') {
              query.set(param.name, val);
            }
          }
          const qs = query.toString();
          const url = resolvedPath + (qs ? '?' + qs : '');
          const headers = {};
          const accept = document.getElementById('acceptInput').value.trim();
          const csrf = document.getElementById('csrfInput').value.trim();
          const sig = document.getElementById('sigInput').value.trim();
          if (accept) headers['Accept'] = accept;
          if (csrf) headers['X-CSRF-Token'] = csrf;
          if (sig) headers['Signature'] = sig;
          const payload = bodyTextarea ? bodyTextarea.value : null;
          if (payload !== null) headers['Content-Type'] = 'application/activity+json';
          return { url, headers, payload };
        }

        runBtn.addEventListener('click', async () => {
          const { url, headers, payload } = buildRequest();
          respOut.style.display = 'block';
          respOut.textContent = 'Sending ' + method.toUpperCase() + ' ' + url + ' ...';
          try {
            const r = await fetch(url, {
              method: method.toUpperCase(),
              headers,
              credentials: 'same-origin',
              body: payload !== null ? payload : undefined
            });
            const text = await r.text();
            let formatted = text;
            try { formatted = JSON.stringify(JSON.parse(text), null, 2); } catch (_) {}
            respOut.textContent = 'HTTP ' + r.status + ' ' + r.statusText + '\\n\\n' + formatted;
          } catch (err) {
            respOut.textContent = 'Request error: ' + err.message;
          }
        });

        curlBtn.addEventListener('click', () => {
          const { url, headers, payload } = buildRequest();
          const parts = ['curl -i -X ' + method.toUpperCase()];
          for (const [k, v] of Object.entries(headers)) parts.push("-H '" + k + ": " + v + "'");
          if (payload !== null) parts.push("-d '" + payload.replace(/'/g, "'\\\\''") + "'");
          parts.push("'" + baseUrl + url + "'");
          navigator.clipboard && navigator.clipboard.writeText(parts.join(' \\\\\\n  '));
          curlBtn.textContent = 'Copied!';
          setTimeout(() => { curlBtn.textContent = 'Copy curl'; }, 1200);
        });

        const respHead = document.createElement('div');
        respHead.className = 'subhead';
        respHead.textContent = 'Responses';
        body.appendChild(respHead);

        const table = document.createElement('table');
        table.className = 'resp-table';
        let rows = '<thead><tr><th>Status</th><th>Description</th></tr></thead><tbody>';
        for (const [code, rObj] of Object.entries(op.responses || {})) {
          const r = resolveRef(rObj);
          rows += '<tr><td><code>' + escapeHtml(code) + '</code></td><td>' +
            escapeHtml((r && r.description) || '') + '</td></tr>';
        }
        rows += '</tbody>';
        table.innerHTML = rows;
        body.appendChild(table);

        card.appendChild(header);
        card.appendChild(body);
        return card;
      }

      document.getElementById('filter').addEventListener('input', e => renderAll(e.target.value));
      renderAll();
    })();
    """
  end
end
