defmodule AmicApi.Web.Page do
  @moduledoc """
  The web GUI: a single self-contained page for requesting graphs.

  ## Why server-rendered HTML with inline assets

  No build step, no npm, no bundler. The page is one string served from the
  router, which means deploying Amic stays `mix run --no-halt` and there is
  nothing to keep in sync. For a page this size that is the right trade — a
  bundler would add a toolchain to maintain for no benefit.

  ## Design

  Dark, high-contrast, generous whitespace: the visual language of modern
  developer tooling rather than a 2010s admin panel. System font stack so it
  renders natively on every platform, and a single accent colour used sparingly.

  The layout is a two-column split on wide screens (form left, results right)
  collapsing to one column on narrow ones, so it is usable on a phone.

  ## Behaviour

  The form calls `GET /v1/graph/:ap_id` and renders the response. Because that
  endpoint is hourly-limited, a 429 is a normal outcome rather than an error: the
  page shows the wait time and does not pretend something broke.
  """

  @doc """
  The page HTML.
  """
  @spec html() :: String.t()
  def html do
    """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Amic — federated subscription suggestions</title>
    <style>#{css()}</style>
    </head>
    <body>
    #{body()}
    <script>#{js()}</script>
    </body>
    </html>
    """
  end

  defp css do
    """
    :root {
      --bg: #0b0d10;
      --panel: #14181d;
      --panel-2: #1b2027;
      --border: #262d36;
      --text: #e6edf3;
      --muted: #8b98a5;
      --accent: #4f9cf9;
      --accent-dim: #1f3a5f;
      --good: #3fb950;
      --warn: #d29922;
      --bad: #f85149;
      --radius: 10px;
    }
    * { box-sizing: border-box; }
    html, body { margin: 0; padding: 0; }
    body {
      background: var(--bg);
      color: var(--text);
      font: 15px/1.6 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto,
            "Helvetica Neue", Arial, sans-serif;
      -webkit-font-smoothing: antialiased;
      min-height: 100vh;
    }
    header {
      border-bottom: 1px solid var(--border);
      padding: 20px 32px;
      display: flex;
      align-items: baseline;
      gap: 14px;
      background: var(--panel);
    }
    header h1 { font-size: 19px; margin: 0; letter-spacing: -0.01em; font-weight: 600; }
    header .tag { color: var(--muted); font-size: 13px; }
    main {
      max-width: 1180px;
      margin: 0 auto;
      padding: 32px;
      display: grid;
      grid-template-columns: 380px 1fr;
      gap: 28px;
      align-items: start;
    }
    @media (max-width: 900px) {
      main { grid-template-columns: 1fr; padding: 20px; }
      header { padding: 16px 20px; }
    }
    .panel {
      background: var(--panel);
      border: 1px solid var(--border);
      border-radius: var(--radius);
      padding: 24px;
    }
    .panel h2 {
      font-size: 13px;
      text-transform: uppercase;
      letter-spacing: 0.08em;
      color: var(--muted);
      margin: 0 0 18px;
      font-weight: 600;
    }
    label {
      display: block;
      font-size: 13px;
      color: var(--muted);
      margin-bottom: 6px;
      font-weight: 500;
    }
    input[type="text"], input[type="number"] {
      width: 100%;
      background: var(--bg);
      border: 1px solid var(--border);
      border-radius: 8px;
      color: var(--text);
      padding: 10px 12px;
      font-size: 14px;
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
      transition: border-color .15s, box-shadow .15s;
    }
    input:focus {
      outline: none;
      border-color: var(--accent);
      box-shadow: 0 0 0 3px var(--accent-dim);
    }
    .field { margin-bottom: 16px; }
    .row { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
    button {
      width: 100%;
      background: var(--accent);
      color: #04101f;
      border: none;
      border-radius: 8px;
      padding: 11px 16px;
      font-size: 14px;
      font-weight: 600;
      cursor: pointer;
      transition: filter .15s, opacity .15s;
    }
    button:hover:not(:disabled) { filter: brightness(1.1); }
    button:disabled { opacity: .55; cursor: not-allowed; }
    .hint { font-size: 12px; color: var(--muted); margin-top: 10px; line-height: 1.5; }
    .status { margin-top: 16px; font-size: 13px; padding: 12px 14px; border-radius: 8px; display: none; }
    .status.show { display: block; }
    .status.err { background: rgba(248,81,73,.1); border: 1px solid rgba(248,81,73,.35); color: #ffb3ae; }
    .status.warn { background: rgba(210,153,34,.1); border: 1px solid rgba(210,153,34,.35); color: #f0c674; }
    .status.ok { background: rgba(63,185,80,.1); border: 1px solid rgba(63,185,80,.35); color: #7ee787; }
    .empty {
      color: var(--muted);
      text-align: center;
      padding: 64px 24px;
      font-size: 14px;
      line-height: 1.7;
    }
    .empty strong { color: var(--text); display: block; margin-bottom: 6px; font-size: 15px; }
    .stats { display: flex; gap: 24px; margin-bottom: 22px; flex-wrap: wrap; }
    .stat .n { font-size: 24px; font-weight: 600; letter-spacing: -0.02em; }
    .stat .l { font-size: 12px; color: var(--muted); text-transform: uppercase; letter-spacing: .06em; }
    .sugg { border: 1px solid var(--border); border-radius: 8px; padding: 14px 16px; margin-bottom: 10px; background: var(--panel-2); }
    .sugg .who { display: flex; justify-content: space-between; gap: 12px; align-items: baseline; }
    .sugg .who a { color: var(--accent); text-decoration: none; font-size: 14px; font-weight: 500; word-break: break-all; }
    .sugg .who a:hover { text-decoration: underline; }
    .sugg .score { font-size: 12px; color: var(--muted); font-family: ui-monospace, monospace; white-space: nowrap; }
    .sugg ul { margin: 8px 0 0; padding-left: 18px; color: var(--muted); font-size: 13px; }
    .sugg li { margin: 2px 0; }
    .bar { height: 3px; background: var(--border); border-radius: 2px; margin-top: 10px; overflow: hidden; }
    .bar span { display: block; height: 100%; background: var(--accent); }
    .node { display: inline-block; font-size: 12px; padding: 3px 9px; border-radius: 999px;
            background: var(--panel-2); border: 1px solid var(--border); color: var(--muted);
            margin: 0 6px 6px 0; font-family: ui-monospace, monospace; }
    .node.seed { border-color: var(--accent); color: var(--accent); }
    """
  end

  defp body do
    """
    <header>
      <h1>Amic</h1>
      <span class="tag">federated subscription suggestions</span>
    </header>

    <main>
      <section class="panel">
        <h2>Request a graph</h2>
        <form id="form">
          <div class="field">
            <label for="ap-id">Person of interest</label>
            <input id="ap-id" name="ap_id" type="text" required
                   placeholder="https://mastodon.example/users/alice"
                   value="https://fosstodon.org/users/kev">
          </div>
          <div class="row">
            <div class="field">
              <label for="limit">Suggestions</label>
              <input id="limit" name="limit" type="number" min="1" max="100" value="10">
            </div>
            <div class="field">
              <label for="langs">Languages</label>
              <input id="langs" name="langs" type="text" placeholder="ca, en">
            </div>
          </div>
          <button id="submit" type="submit">Request graph</button>
          <p class="hint">
            A graph may be requested once per hour per actor. Requests inside the
            window are answered with the time remaining rather than queued.
          </p>
          <div id="status" class="status"></div>
        </form>
      </section>

      <section class="panel" id="result">
        <div class="empty">
          <strong>No graph yet</strong>
          Enter an actor and request their neighbourhood.
        </div>
      </section>
    </main>
    """
  end

  defp js do
    """
    (function () {
      var form = document.getElementById('form');
      var submit = document.getElementById('submit');
      var status = document.getElementById('status');
      var result = document.getElementById('result');

      function showStatus(kind, message) {
        status.className = 'status show ' + kind;
        status.textContent = message;
      }

      function clearStatus() {
        status.className = 'status';
        status.textContent = '';
      }

      function esc(s) {
        return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
          return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
        });
      }

      function shortName(id) {
        var parts = String(id).split('/');
        return parts[parts.length - 1] || id;
      }

      function render(data) {
        var suggestions = data.suggestions || [];
        var nodes = data.nodes || [];

        var html = '';

        html += '<h2>Graph for ' + esc(shortName(data.personOfInterest)) + '</h2>';

        html += '<div class="stats">';
        html += '<div class="stat"><div class="n">' + nodes.length + '</div><div class="l">actors</div></div>';
        html += '<div class="stat"><div class="n">' + (data.edges || []).length + '</div><div class="l">edges</div></div>';
        html += '<div class="stat"><div class="n">' + suggestions.length + '</div><div class="l">suggestions</div></div>';
        html += '</div>';

        if (suggestions.length === 0) {
          html += '<div class="empty"><strong>No suggestions</strong>' +
                  'This neighbourhood is too small to rank, or everyone is already followed.</div>';
        } else {
          var max = Math.max.apply(null, suggestions.map(function (s) { return Math.abs(s.confidence) || 0; })) || 1;

          suggestions.forEach(function (s, i) {
            var pct = Math.max(2, Math.round((Math.abs(s.confidence) / max) * 100));
            html += '<div class="sugg">';
            html += '<div class="who">';
            html += '<a href="' + esc(s.actor) + '" target="_blank" rel="noopener">' +
                    (i + 1) + '. ' + esc(s.actor) + '</a>';
            html += '<span class="score">' + Number(s.confidence).toFixed(3) + '</span>';
            html += '</div>';
            html += '<div class="bar"><span style="width:' + pct + '%"></span></div>';
            if (s.reasons && s.reasons.length) {
              html += '<ul>';
              s.reasons.forEach(function (r) { html += '<li>' + esc(r) + '</li>'; });
              html += '</ul>';
            }
            html += '</div>';
          });
        }

        html += '<h2 style="margin-top:26px">Actors in the neighbourhood</h2>';
        nodes.slice(0, 60).forEach(function (n) {
          html += '<span class="node' + (n.seed ? ' seed' : '') + '">' + esc(shortName(n.id)) + '</span>';
        });

        result.innerHTML = html;
      }

      form.addEventListener('submit', function (e) {
        e.preventDefault();
        clearStatus();

        var apId = document.getElementById('ap-id').value.trim();
        if (!apId) { showStatus('err', 'Enter an actor id.'); return; }

        var limit = document.getElementById('limit').value || '10';
        var langs = document.getElementById('langs').value.trim();

        var url = '/v1/graph/' + encodeURIComponent(apId) + '?limit=' + encodeURIComponent(limit);
        if (langs) { url += '&langs=' + encodeURIComponent(langs); }

        submit.disabled = true;
        submit.textContent = 'Requesting…';

        fetch(url, { headers: { accept: 'application/json' } })
          .then(function (res) {
            return res.json().then(function (body) { return { status: res.status, body: body }; });
          })
          .then(function (r) {
            if (r.status === 200) {
              showStatus('ok', 'Graph loaded.');
              render(r.body);
            } else if (r.status === 429) {
              var wait = r.body.message || 'This graph was requested recently.';
              showStatus('warn', wait);
            } else if (r.status === 404) {
              showStatus('err', 'That actor is not in the index — it may not have been crawled.');
            } else {
              showStatus('err', (r.body && r.body.message) || 'Request failed.');
            }
          })
          .catch(function () {
            showStatus('err', 'Could not reach the server.');
          })
          .then(function () {
            submit.disabled = false;
            submit.textContent = 'Request graph';
          });
      });
    })();
    """
  end
end
