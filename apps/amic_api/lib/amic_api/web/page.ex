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
      /* Graph rendering: `--fg` aliases the text colour so SVG can reference it
         without duplicating the palette. */
      --fg: #e6edf3;
      --edge: #3a4450;
      --node: #5f6b7a;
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
      padding: 18px 32px;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 14px;
      background: var(--panel);
      flex-wrap: wrap;
    }
    header .brand { display: flex; align-items: baseline; gap: 14px; }
    header h1 { font-size: 19px; margin: 0; letter-spacing: -0.01em; font-weight: 600; }
    header .tag { color: var(--muted); font-size: 13px; }
    header nav { display: flex; align-items: center; gap: 14px; font-size: 13px; }
    header nav a, header nav button.link {
      color: var(--muted); text-decoration: none; background: none; border: none;
      padding: 0; font: inherit; cursor: pointer; width: auto; font-weight: 500;
    }
    header nav a:hover, header nav button.link:hover { color: var(--text); }
    .hist-box { margin-top: 22px; padding-top: 18px; border-top: 1px solid var(--border); display: none; }
    .hist-box.show { display: block; }
    .hist-item {
      display: block; width: 100%; text-align: left; background: var(--panel-2);
      border: 1px solid var(--border); border-radius: 6px; color: var(--text);
      padding: 7px 10px; margin-bottom: 6px; font-size: 12px;
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace; cursor: pointer;
    }
    .hist-item:hover { border-color: var(--accent); }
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
    .graph-wrap {
      margin-top: 10px;
      background: var(--panel-2);
      border: 1px solid var(--border);
      border-radius: var(--radius);
      overflow: hidden;
    }
    .graph-wrap svg { display: block; }
    .matches { position: relative; }
    .matches .match {
      display: block; width: 100%; text-align: left; cursor: pointer;
      background: var(--panel-2); border: 1px solid var(--border);
      border-top: none; color: var(--text); padding: 9px 12px;
      font-size: 13px; font-family: inherit;
    }
    .matches .match:hover, .matches .match:focus { background: var(--accent-dim); outline: none; }
    .matches .match .host { color: var(--muted); }
    """
  end

  defp body do
    """
    <header>
      <div class="brand">
        <h1>Amic</h1>
        <span class="tag">federated subscription suggestions</span>
      </div>
      <nav id="nav">
        <a href="/account" id="nav-account" style="display:none">Account</a>
        <a href="/admin" id="nav-admin" style="display:none">Admin</a>
        <a href="/login" id="nav-login">Sign in</a>
        <a href="/register" id="nav-register">Register</a>
        <button type="button" id="nav-logout" class="link" style="display:none">Sign out</button>
      </nav>
    </header>

    <main>
      <section class="panel">
        <h2>Request a graph</h2>
        <form id="form">
          <div class="field">
            <label for="ap-id">Person of interest</label>
            <input id="ap-id" name="ap_id" type="text" required autocomplete="off"
                   placeholder="https://mastodon.example/users/alice or @alice@mastodon.example"
                   value="https://fosstodon.org/users/kev">
            <div id="matches" class="matches" role="listbox" aria-label="Matching actors"></div>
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
        <div id="hist-box" class="hist-box">
          <h2>Recent history</h2>
          <div id="hist-list"></div>
        </div>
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

      function safeHref(url) {
        var s = String(url == null ? '' : url);
        return /^https?:\/\//i.test(s) ? s : '#';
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
            html += '<a href="' + esc(safeHref(s.actor)) + '" target="_blank" rel="noopener">' +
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

        html += '<h2 style="margin-top:26px">Graph</h2>';
        html += '<div id="graph-wrap" class="graph-wrap"><svg id="graph" role="img" aria-label="Neighbourhood graph"></svg></div>';

        result.innerHTML = html;
        drawGraph(data);
      }

      // A small force-directed layout in plain SVG.
      //
      // No library: the payload is bounded (a few hundred nodes at most), and
      // adding a dependency to draw a few circles would be disproportionate.
      // The simulation is a fixed iteration count rather than an animation, so
      // the result is stable and screenshot-able.
      function drawGraph(data) {
        var svg = document.getElementById('graph');
        if (!svg) { return; }

        var nodes = (data.nodes || []).slice(0, 120);
        var edges = (data.edges || []).filter(function (e) {
          return nodes.some(function (n) { return n.id === e.from; }) &&
                 nodes.some(function (n) { return n.id === e.to; });
        });

        if (nodes.length === 0) {
          svg.outerHTML = '<div class="empty">No actors to draw.</div>';
          return;
        }

        var W = svg.parentNode.clientWidth || 720;
        var H = 420;
        svg.setAttribute('viewBox', '0 0 ' + W + ' ' + H);
        svg.setAttribute('width', '100%');
        svg.setAttribute('height', H);

        var idx = {};
        var pts = nodes.map(function (n, i) {
          idx[n.id] = i;
          // Deterministic start: a circle, so the layout is reproducible.
          var a = (i / nodes.length) * Math.PI * 2;
          return { x: W / 2 + Math.cos(a) * (W / 3), y: H / 2 + Math.sin(a) * (H / 3), n: n };
        });

        var links = edges.map(function (e) {
          return { a: idx[e.from], b: idx[e.to] };
        }).filter(function (l) { return l.a !== undefined && l.b !== undefined; });

        // Force simulation: repulsion between all pairs, attraction along links.
        var k = Math.sqrt((W * H) / Math.max(pts.length, 1)) * 0.6;

        for (var iter = 0; iter < 220; iter++) {
          var i, j, dx, dy, d;

          for (i = 0; i < pts.length; i++) {
            for (j = i + 1; j < pts.length; j++) {
              dx = pts[i].x - pts[j].x;
              dy = pts[i].y - pts[j].y;
              d = Math.sqrt(dx * dx + dy * dy) || 0.01;
              var rep = (k * k) / d / 8;
              pts[i].x += (dx / d) * rep; pts[i].y += (dy / d) * rep;
              pts[j].x -= (dx / d) * rep; pts[j].y -= (dy / d) * rep;
            }
          }

          for (i = 0; i < links.length; i++) {
            var a = pts[links[i].a], b = pts[links[i].b];
            dx = a.x - b.x; dy = a.y - b.y;
            d = Math.sqrt(dx * dx + dy * dy) || 0.01;
            var att = (d * d) / k / 40;
            a.x -= (dx / d) * att; a.y -= (dy / d) * att;
            b.x += (dx / d) * att; b.y += (dy / d) * att;
          }

          // Keep everything inside the frame.
          for (i = 0; i < pts.length; i++) {
            pts[i].x = Math.max(24, Math.min(W - 24, pts[i].x));
            pts[i].y = Math.max(24, Math.min(H - 24, pts[i].y));
          }
        }

        var ns = 'http://www.w3.org/2000/svg';
        var parts = [];

        links.forEach(function (l) {
          parts.push('<line x1="' + pts[l.a].x.toFixed(1) + '" y1="' + pts[l.a].y.toFixed(1) +
            '" x2="' + pts[l.b].x.toFixed(1) + '" y2="' + pts[l.b].y.toFixed(1) +
            '" stroke="var(--edge)" stroke-width="1" opacity="0.55"/>');
        });

        pts.forEach(function (p) {
          var r = p.n.seed ? 11 : 6;
          var fill = p.n.seed ? 'var(--accent)' : (p.n.suggestable ? 'var(--node)' : 'var(--muted)');
          parts.push('<circle cx="' + p.x.toFixed(1) + '" cy="' + p.y.toFixed(1) + '" r="' + r +
            '" fill="' + fill + '"><title>' + esc(p.n.id) + '</title></circle>');

          if (p.n.seed) {
            parts.push('<text x="' + p.x.toFixed(1) + '" y="' + (p.y - 16).toFixed(1) +
              '" text-anchor="middle" font-size="12" fill="var(--fg)">' + esc(shortName(p.n.id)) + '</text>');
          }
        });

        svg.innerHTML = parts.join('');
      }

      // Actor lookup: turn a handle into an id as the person types.
      //
      // Debounced, because firing a request per keystroke is exactly the kind of
      // unprompted load this project avoids. Two characters minimum, and the
      // previous request is abandoned when a newer one starts.
      var apInput = document.getElementById('ap-id');
      var matches = document.getElementById('matches');
      var searchTimer = null;
      var searchSeq = 0;

      function clearMatches() { matches.innerHTML = ''; }

      function showMatches(list) {
        if (!list || list.length === 0) { clearMatches(); return; }

        matches.innerHTML = list.map(function (a) {
          return '<button type="button" class="match" role="option" data-id="' + esc(a.id) + '">' +
            esc(a.username || a.id) + ' <span class="host">' + esc(a.host || '') + '</span></button>';
        }).join('');
      }

      matches.addEventListener('click', function (e) {
        var btn = e.target.closest('.match');
        if (!btn) { return; }
        apInput.value = btn.getAttribute('data-id');
        clearMatches();
        apInput.focus();
      });

      apInput.addEventListener('input', function () {
        var q = apInput.value.trim();
        clearMatches();

        if (q.length < 2) { return; }

        if (searchTimer) { clearTimeout(searchTimer); }

        searchTimer = setTimeout(function () {
          var seq = ++searchSeq;

          fetch('/v1/search?q=' + encodeURIComponent(q) + '&limit=6', {
            headers: { accept: 'application/json' }
          })
            .then(function (res) { return res.json(); })
            .then(function (body) {
              // Ignore a stale response: a newer keystroke already won.
              if (seq !== searchSeq) { return; }
              showMatches(body.actors || []);
            })
            .catch(function () { clearMatches(); });
        }, 250);
      });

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
              loadHistory();
            } else if (r.status === 202) {
              showStatus('warn', (r.body && r.body.message) || 'Crawl queued — try again in an hour.');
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

      // Session navigation & signed-in history.
      var authCsrf = '';
      var histBox = document.getElementById('hist-box');
      var histList = document.getElementById('hist-list');

      function loadHistory() {
        if (!authCsrf) { return; }
        fetch('/v1/me/history?limit=8', { headers: { accept: 'application/json' } })
          .then(function (r) { return r.json(); })
          .then(function (d) {
            var items = d.items || [];
            if (items.length === 0) { histBox.className = 'hist-box'; return; }
            histBox.className = 'hist-box show';
            histList.innerHTML = items.map(function (h) {
              return '<button type="button" class="hist-item" data-q="' + esc(h.query) + '">' +
                esc(h.query) + '</button>';
            }).join('');
          })
          .catch(function () {});
      }

      if (histList) {
        histList.addEventListener('click', function (e) {
          var btn = e.target.closest('.hist-item');
          if (!btn) { return; }
          document.getElementById('ap-id').value = btn.getAttribute('data-q');
          form.dispatchEvent(new Event('submit'));
        });
      }

      fetch('/v1/me', { headers: { accept: 'application/json' } })
        .then(function (r) { return r.json(); })
        .then(function (d) {
          if (d.authenticated && d.user) {
            authCsrf = d.csrf_token || '';
            var acct = document.getElementById('nav-account');
            acct.textContent = '@' + d.user.username;
            acct.style.display = '';
            if (d.user.role === 'admin') { document.getElementById('nav-admin').style.display = ''; }
            document.getElementById('nav-login').style.display = 'none';
            document.getElementById('nav-register').style.display = 'none';
            var lout = document.getElementById('nav-logout');
            lout.style.display = '';
            lout.addEventListener('click', function () {
              fetch('/v1/auth/logout', { method: 'POST', headers: { 'x-csrf-token': authCsrf } })
                .then(function () { window.location.reload(); });
            });
            loadHistory();
          }
        })
        .catch(function () {});

      // `?actor=<ap_id>` loads that graph on page load, so a result can be
      // linked to, bookmarked, or captured without a manual click.
      var initial = new URLSearchParams(window.location.search).get('actor');
      if (initial) {
        document.getElementById('ap-id').value = initial;
        form.dispatchEvent(new Event('submit'));
      }
    })();
    """
  end
end
