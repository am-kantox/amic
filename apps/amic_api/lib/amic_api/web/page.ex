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
    <meta name="theme-color" content="#0b0d10">
    <title>Amic — federated subscription suggestions</title>
    #{AmicApi.Web.Meta.tags("Amic — federated subscription suggestions", "/")}
    <link rel="icon" href="/favicon.ico" sizes="any">
    <link rel="icon" type="image/png" sizes="16x16" href="/static/favicon-16x16.png">
    <link rel="icon" type="image/png" sizes="32x32" href="/static/favicon-32x32.png">
    <link rel="icon" type="image/png" sizes="48x48" href="/static/favicon-48x48.png">
    <link rel="apple-touch-icon" sizes="180x180" href="/apple-touch-icon.png">
    <link rel="manifest" href="/site.webmanifest">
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
      --followed: #f0883e;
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
      position: sticky;
      top: 0;
      z-index: 20;
      border-bottom: 1px solid var(--border);
      padding: 16px 32px;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 14px;
      background: var(--panel);
      flex-wrap: wrap;
    }
    header .brand { display: flex; align-items: center; gap: 12px; }
    header .logo { width: 28px; height: 28px; display: block; flex-shrink: 0; }
    header h1 { font-size: 19px; margin: 0; letter-spacing: -0.01em; font-weight: 600; }
    header .tag { color: var(--muted); font-size: 13px; }
    header nav { display: flex; align-items: center; gap: 10px; font-size: 13px; }
    header nav a, header nav button.link {
      color: var(--text); text-decoration: none; background: var(--panel-2);
      border: 1px solid var(--border); border-radius: 7px;
      padding: 6px 12px; font: inherit; cursor: pointer; width: auto; font-weight: 500;
    }
    header nav a.primary { background: var(--accent); color: #04101f; border-color: var(--accent); font-weight: 600; }
    header nav a:hover, header nav button.link:hover { filter: brightness(1.1); }
    .login-card { margin-top: 22px; padding-top: 18px; border-top: 1px solid var(--border); }
    .login-card .inline-row { display: flex; gap: 8px; }
    .login-card .inline-row input { flex: 1; }
    .login-card .inline-row button { width: auto; white-space: nowrap; padding: 10px 14px; }
    .login-card .sublinks { margin-top: 8px; font-size: 12px; color: var(--muted); }
    .login-card .sublinks a { color: var(--accent); text-decoration: none; }
    .login-card .sublinks a:hover { text-decoration: underline; }
    .graph-bar {
      display: flex; align-items: center; justify-content: space-between;
      gap: 12px; margin-bottom: 8px; flex-wrap: wrap;
    }
    .graph-legend { display: flex; gap: 16px; font-size: 12px; color: var(--muted); flex-wrap: wrap; }
    .graph-legend span { display: inline-flex; align-items: center; gap: 6px; }
    .graph-legend i { display: inline-block; width: 9px; height: 9px; border-radius: 50%; }
    .graph-controls { display: inline-flex; align-items: center; gap: 6px; }
    .graph-controls button {
      width: auto; background: var(--panel-2); color: var(--text);
      border: 1px solid var(--border); border-radius: 6px;
      padding: 3px 9px; font-size: 12px; font-weight: 500; line-height: 1.4;
    }
    .graph-controls button:hover:not(:disabled) { border-color: var(--accent); color: var(--accent); filter: none; }
    .graph-zoom-pct {
      font-size: 11px; color: var(--muted); min-width: 38px; text-align: center;
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
    }
    .note-banner {
      background: rgba(79,156,249,.1); border: 1px solid rgba(79,156,249,.35);
      color: #a8d1ff; border-radius: 8px; padding: 10px 14px; font-size: 13px; margin-bottom: 14px;
    }
    .graph-hdr { display: flex; justify-content: space-between; align-items: center; gap: 12px; margin-bottom: 18px; flex-wrap: wrap; }
    .graph-hdr h2 { margin: 0; }
    .refresh-btn {
      width: auto; background: var(--panel-2); color: var(--text);
      border: 1px solid var(--border); padding: 6px 12px; font-size: 12px; font-weight: 500;
    }
    .refresh-btn:hover:not(:disabled) { border-color: var(--accent); color: var(--accent); filter: none; }
    .hist-box { margin-top: 22px; padding-top: 18px; border-top: 1px solid var(--border); display: none; }
    .hist-box.show { display: block; }
    .hist-item {
      display: block; width: 100%; text-align: left; background: var(--panel-2);
      border: 1px solid var(--border); border-radius: 6px; color: var(--text);
      padding: 7px 10px; margin-bottom: 6px; font-size: 12px;
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace; cursor: pointer;
      overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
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
    .sugg .summary { margin: 6px 0 0; font-size: 13px; color: #c9d1d9; line-height: 1.5; }
    .sugg ul { margin: 8px 0 0; padding-left: 18px; color: var(--muted); font-size: 13px; }
    .sugg li { margin: 2px 0; }
    .bar { height: 3px; background: var(--border); border-radius: 2px; margin-top: 10px; overflow: hidden; }
    .bar span { display: block; height: 100%; background: var(--accent); }
    .node { display: inline-flex; align-items: center; gap: 6px; font-size: 12px; padding: 3px 9px; border-radius: 999px;
            background: var(--panel-2); border: 1px solid var(--border); color: var(--muted);
            margin: 0 6px 6px 0; font-family: ui-monospace, monospace; text-decoration: none;
            transition: border-color .15s, color .15s; }
    .node:hover { border-color: var(--accent); color: var(--text); }
    .node.seed { border-color: var(--accent); color: var(--accent); }
    .node.top10 { border-color: rgba(63,185,80,.55); color: #7ee787; }
    .node.next20 { border-color: rgba(79,156,249,.5); color: #a8d1ff; }
    .node.followed { border-color: rgba(240,136,62,.55); color: #f6b078; }
    .node.approved { border-color: rgba(63,185,80,.75); color: #7ee787; background: rgba(63,185,80,.08); }
    /* The approve toggle sits inside the pill's rounded border, after the handle. */
    .node .approve-btn {
      width: auto; display: inline-flex; align-items: center; justify-content: center;
      background: transparent; color: inherit; border: 1px solid currentColor;
      border-radius: 999px; padding: 0 5px; margin: 0; font: inherit; font-size: 12px;
      line-height: 1.5; opacity: .55; cursor: pointer; flex-shrink: 0;
    }
    .node .approve-btn:hover:not(:disabled) { opacity: 1; filter: none; }
    .node.approved .approve-btn { opacity: .9; }
    .cluster-group { margin-bottom: 14px; }
    .cluster-label { font-size: 11px; text-transform: uppercase; letter-spacing: .06em;
                     color: var(--muted); margin: 0 0 8px; font-weight: 600; }
    .approved-box { margin-top: 26px; }
    .approved-hdr { display: flex; align-items: center; justify-content: space-between;
                    gap: 12px; margin-bottom: 12px; flex-wrap: wrap; }
    .approved-hdr h2 { margin: 0; }
    .approved-actions { display: inline-flex; gap: 6px; align-items: center; }
    .approved-actions button {
      width: auto; background: var(--panel-2); color: var(--text);
      border: 1px solid var(--border); border-radius: 6px;
      padding: 4px 10px; font-size: 12px; font-weight: 500;
    }
    .approved-actions button:hover:not(:disabled) { border-color: var(--accent); color: var(--accent); filter: none; }
    .approved-list { display: flex; flex-wrap: wrap; gap: 6px; }
    .approved-list .node { font-family: ui-monospace, monospace; }
    .approved-list .empty-inline { color: var(--muted); font-size: 13px; }
    /* The note rides inside the pill, after the handle and before the toggle. */
    .node .node-note {
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      font-size: 11px; color: var(--muted); max-width: 22ch;
      overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
    }
    .graph-node { cursor: pointer; }
    .graph-node:hover circle { filter: brightness(1.2); }
    .actor-card {
      position: fixed;
      z-index: 60;
      display: none;
      pointer-events: none;
      width: 280px;
      max-width: calc(100vw - 24px);
      background: #161b22;
      border: 1px solid #30363d;
      border-radius: 10px;
      padding: 12px 14px;
      box-shadow: 0 12px 32px rgba(0,0,0,.55);
      font-size: 12px;
      line-height: 1.45;
      color: var(--text);
    }
    .actor-card.show { display: block; }
    .actor-card .ac-head { display: flex; justify-content: space-between; align-items: baseline; gap: 8px; margin-bottom: 6px; }
    .actor-card .ac-name { font-weight: 600; font-size: 13px; color: var(--text); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .actor-card .ac-badge {
      font-size: 10px; text-transform: uppercase; letter-spacing: .05em;
      padding: 2px 7px; border-radius: 999px; border: 1px solid var(--border); color: var(--muted); white-space: nowrap;
    }
    .actor-card .ac-badge.seed { border-color: var(--accent); color: var(--accent); }
    .actor-card .ac-badge.followed { border-color: rgba(240,136,62,.6); color: #f6b078; }
    .actor-card .ac-badge.sugg { border-color: rgba(63,185,80,.6); color: #7ee787; }
    .actor-card .ac-incl { color: #c9d1d9; margin-bottom: 8px; }
    .actor-card .ac-tags { display: flex; flex-wrap: wrap; gap: 4px; margin-bottom: 6px; }
    .actor-card .ac-tag {
      font-size: 11px; padding: 1px 7px; border-radius: 999px;
      background: var(--panel-2); border: 1px solid var(--border); color: #a8d1ff;
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
    }
    .actor-card .ac-meta { color: var(--muted); font-size: 11px; display: flex; justify-content: space-between; gap: 8px; }
    .graph-wrap {
      margin-top: 10px;
      background: var(--panel-2);
      border: 1px solid var(--border);
      border-radius: var(--radius);
      overflow: hidden;
      cursor: grab;
      user-select: none;
      touch-action: none;
    }
    .graph-wrap.grabbing { cursor: grabbing; }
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
        <img class="logo" src="/static/logo-64.png" srcset="/static/logo-64.png 1x, /static/logo-128.png 2x" width="28" height="28" alt="Amic">
        <h1>Amic</h1>
        <span class="tag">federated subscription suggestions</span>
      </div>
      <nav id="nav">
        <a href="/docs">Docs</a>
        <a href="/account" id="nav-account" style="display:none">Account</a>
        <a href="/admin" id="nav-admin" style="display:none">Admin</a>
        <a href="/login" id="nav-login" class="primary">Sign in</a>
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
        <div id="login-card" class="login-card">
          <h2>Sign in with Fediverse</h2>
          <form id="home-fedi-form">
            <div class="inline-row">
              <input id="home-fedi-instance" type="text" placeholder="mastodon.social or @you@host" required>
              <button id="home-fedi-btn" type="submit">Sign in</button>
            </div>
            <div id="home-fedi-status" class="status"></div>
          </form>
          <p class="sublinks">
            Or <a href="/login">sign in with a local account</a> · <a href="/register">Register on this node</a>
          </p>
        </div>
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
    <div id="actor-card" class="actor-card" role="tooltip" aria-hidden="true"></div>
    """
  end

  defp js do
    """
    (function () {
      var form = document.getElementById('form');
      var submit = document.getElementById('submit');
      var status = document.getElementById('status');
      var result = document.getElementById('result');
      var actorCard = document.getElementById('actor-card');
      var nodeLookup = {};
      var suggLookup = {};

      // Populated once /v1/me answers. The approved-suggestions buttons and the
      // history box both need it, and both are wired up before that answer
      // arrives, so it is declared here rather than next to the sign-in code.
      var authCsrf = '';

      // Approved suggestions: the local list of actors this signed-in user has
      // said yes to. Kept server-side (so it follows the account across
      // browsers) and mirrored here so the +/- buttons can render instantly.
      var approvedSet = {};
      var approvedList = [];

      // Approving is a curation decision, not a federation act: nothing is sent
      // to the approved actor's server. Signed-out visitors get no buttons at
      // all rather than a button that always fails.
      function approveButton(actorId) {
        if (!authCsrf) { return ''; }
        var on = !!approvedSet[actorId];
        return '<button type="button" class="approve-btn" data-approve="' + esc(actorId) + '"' +
          ' aria-pressed="' + (on ? 'true' : 'false') + '"' +
          ' title="' + (on ? 'Remove from approved suggestions' : 'Add to approved suggestions') + '"' +
          ' aria-label="' + (on ? 'Remove from approved suggestions' : 'Add to approved suggestions') + '">' +
          (on ? '&minus;' : '+') + '</button>';
      }

      function loadApproved() {
        if (!authCsrf) { approvedSet = {}; approvedList = []; renderApprovedBox(); return; }
        fetch('/v1/me/approved', { headers: { accept: 'application/json' } })
          .then(function (r) { return r.json(); })
          .then(function (d) {
            approvedList = (d && d.items) || [];
            approvedSet = {};
            approvedList.forEach(function (it) { approvedSet[it.actor] = true; });
            refreshApproveButtons();
            renderApprovedBox();
          })
          .catch(function () {});
      }

      function refreshApproveButtons() {
        var btns = result.querySelectorAll('[data-approve]');
        for (var i = 0; i < btns.length; i++) {
          var id = btns[i].getAttribute('data-approve');
          var on = !!approvedSet[id];
          btns[i].innerHTML = on ? '&minus;' : '+';
          btns[i].setAttribute('aria-pressed', on ? 'true' : 'false');
          btns[i].title = on ? 'Remove from approved suggestions' : 'Add to approved suggestions';
          btns[i].setAttribute('aria-label', btns[i].title);
          var pill = btns[i].closest('.node');
          if (pill) { pill.classList.toggle('approved', on); }
        }
      }

      function renderApprovedBox() {
        var box = document.getElementById('approved-box');
        if (!box) { return; }
        if (!authCsrf) { box.innerHTML = ''; return; }

        var html = '<div class="approved-hdr">' +
          '<h2>Approved suggestions (' + approvedList.length + ')</h2>' +
          '<div class="approved-actions">' +
          '<button type="button" id="approved-export"' + (approvedList.length ? '' : ' disabled') +
          ' title="Download this list as JSON, to load on another server">Export</button>' +
          '<button type="button" id="approved-clear"' + (approvedList.length ? '' : ' disabled') +
          ' title="Remove every actor from the approved list">Clear</button>' +
          '</div></div>';

        if (approvedList.length === 0) {
          html += '<div class="approved-list"><span class="empty-inline">' +
            'No approved suggestions yet. Use + next to an actor below to add one.</span></div>';
        } else {
          html += '<div class="approved-list">' +
            approvedList.map(function (it) {
              // The note is the user's own reminder, so it is shown where the
              // pill is — a title attribute would hide it behind a hover.
              var title = it.note ? (' title="' + esc(it.note) + '"') : '';
              return '<span class="node approved" data-node-id="' + esc(it.actor) + '"' + title + '>' +
                '<a href="' + esc(safeHref(it.actor)) + '" target="_blank" rel="noopener" ' +
                'style="color:inherit;text-decoration:none">' + esc(it.handle || shortName(it.actor)) + '</a>' +
                (it.note ? '<span class="node-note">' + esc(it.note) + '</span>' : '') +
                '<button type="button" class="approve-btn" data-approve="' + esc(it.actor) + '"' +
                ' aria-pressed="true" title="Remove from approved suggestions"' +
                ' aria-label="Remove from approved suggestions">&minus;</button></span>';
            }).join('') +
            '</div>';
        }

        box.innerHTML = html;

        // The pills were rendered before the approved list arrived, so bring
        // their buttons in line with it now.
        refreshApproveButtons();

        var exportBtn = document.getElementById('approved-export');
        if (exportBtn) { exportBtn.addEventListener('click', exportApproved); }
        var clearBtn = document.getElementById('approved-clear');
        if (clearBtn) { clearBtn.addEventListener('click', clearApproved); }
      }

      function exportApproved() {
        // A plain JSON document with a `format` key, so an importer can tell it
        // apart from any other JSON it is handed.
        var doc = {
          format: 'amic-approved-suggestions/1',
          exportedAt: new Date().toISOString(),
          actor: (window.AmicAuth && window.AmicAuth.state && window.AmicAuth.state.user)
            ? window.AmicAuth.state.user.actor_id : null,
          items: approvedList.map(function (it) {
            return { actor: it.actor, handle: it.handle || null, approvedAt: it.approvedAt || null };
          })
        };

        var blob = new Blob([JSON.stringify(doc, null, 2)], { type: 'application/json' });
        var url = URL.createObjectURL(blob);
        var a = document.createElement('a');
        a.href = url;
        a.download = 'amic-approved-suggestions.json';
        document.body.appendChild(a);
        a.click();
        document.body.removeChild(a);
        setTimeout(function () { URL.revokeObjectURL(url); }, 0);
      }

      function clearApproved() {
        if (!authCsrf) { return; }
        var ids = approvedList.map(function (it) { return it.actor; });
        if (ids.length === 0) { return; }
        Promise.all(ids.map(function (id) {
          return fetch('/v1/me/approved', {
            method: 'DELETE',
            headers: { 'content-type': 'application/json', 'x-csrf-token': authCsrf },
            body: JSON.stringify({ actor: id })
          }).catch(function () {});
        })).then(function () { loadApproved(); });
      }

      function toggleApproved(actorId) {
        if (!authCsrf) { return; }
        var on = !!approvedSet[actorId];
        var method = on ? 'DELETE' : 'POST';
        fetch('/v1/me/approved', {
          method: method,
          headers: { 'content-type': 'application/json', 'x-csrf-token': authCsrf },
          body: JSON.stringify({ actor: actorId })
        })
          .then(function (r) {
            if (r.status === 200 || r.status === 201) {
              loadApproved();
            } else {
              showStatus('err', 'Could not update the approved list.');
            }
          })
          .catch(function () { showStatus('err', 'Could not reach the server.'); });
      }

      result.addEventListener('click', function (e) {
        var btn = e.target.closest('[data-approve]');
        if (!btn) { return; }
        e.preventDefault();
        e.stopPropagation();
        toggleApproved(btn.getAttribute('data-approve'));
      });

      function buildInclination(n) {
        if (n.inclination) { return n.inclination; }
        var topics = n.topics || [];
        if (topics.length === 1) { return 'Inclines towards ' + topics[0]; }
        if (topics.length === 2) { return 'Inclines towards ' + topics[0] + ' and ' + topics[1]; }
        if (topics.length >= 3) { return 'Inclines towards ' + topics[0] + ', ' + topics[1] + ', and ' + topics[2]; }
        var langs = n.langs || [];
        if (langs.length > 0) { return 'Posts in ' + langs.slice(0, 3).join(', ') + ' (topics not profiled yet)'; }
        return n.host ? ('Active on ' + n.host + ' (content not profiled yet)') : 'Content not profiled yet';
      }

      function showActorCard(nodeId, clientX, clientY) {
        var n = nodeLookup[nodeId];
        if (!n || !actorCard) { return; }

        var handle = n.host ? ('@' + shortName(n.id) + '@' + n.host) : shortName(n.id);
        var badgeText = 'Neighbour';
        var badgeCls = '';
        if (n.seed) { badgeText = 'Seed'; badgeCls = ' seed'; }
        else if (approvedSet[n.id]) { badgeText = 'Approved'; badgeCls = ' sugg'; }
        else if (n.followed) { badgeText = 'Followed'; badgeCls = ' followed'; }
        else if (suggLookup[n.id]) { badgeText = 'Suggested'; badgeCls = ' sugg'; }
        else if (n.cluster === 'top_10') { badgeText = 'Top 10%'; badgeCls = ' sugg'; }
        else if (n.cluster === 'next_20') { badgeText = 'Next 20%'; }

        var html = '<div class="ac-head">' +
          '<span class="ac-name">' + esc(handle) + '</span>' +
          '<span class="ac-badge' + badgeCls + '">' + esc(badgeText) + '</span>' +
          '</div>';
        html += '<div class="ac-incl">' + esc(buildInclination(n)) + '</div>';

        var topics = (n.topics || []).slice(0, 6);
        if (topics.length > 0) {
          html += '<div class="ac-tags">' +
            topics.map(function (t) { return '<span class="ac-tag">' + esc(t) + '</span>'; }).join('') +
            '</div>';
        }

        var langs = (n.langs || []).slice(0, 4);
        var leftMeta = langs.length > 0 ? ('Langs: ' + langs.join(', ')) : (n.host || '');
        var rightMeta = (typeof n.quality === 'number' && !n.seed)
          ? ('Quality ' + Number(n.quality).toFixed(2))
          : '';
        html += '<div class="ac-meta"><span>' + esc(leftMeta) + '</span><span>' + esc(rightMeta) + '</span></div>';

        actorCard.innerHTML = html;
        actorCard.className = 'actor-card show';
        actorCard.setAttribute('aria-hidden', 'false');
        positionActorCard(clientX, clientY);
      }

      function positionActorCard(clientX, clientY) {
        if (!actorCard) { return; }
        var pad = 14;
        var rect = actorCard.getBoundingClientRect();
        var x = clientX + pad;
        var y = clientY + pad;
        if (x + rect.width > window.innerWidth - 10) { x = clientX - rect.width - pad; }
        if (y + rect.height > window.innerHeight - 10) { y = clientY - rect.height - pad; }
        actorCard.style.left = Math.max(10, x) + 'px';
        actorCard.style.top = Math.max(10, y) + 'px';
      }

      function hideActorCard() {
        if (!actorCard) { return; }
        actorCard.className = 'actor-card';
        actorCard.setAttribute('aria-hidden', 'true');
      }

      result.addEventListener('mouseover', function (e) {
        var wrap = document.getElementById('graph-wrap');
        if (wrap && wrap.classList.contains('grabbing')) { return; }
        var el = e.target.closest('[data-node-id]');
        if (!el) { return; }
        showActorCard(el.getAttribute('data-node-id'), e.clientX, e.clientY);
      });
      result.addEventListener('mousemove', function (e) {
        if (actorCard && actorCard.classList.contains('show')) {
          positionActorCard(e.clientX, e.clientY);
        }
      });
      result.addEventListener('mouseout', function (e) {
        var el = e.target.closest('[data-node-id]');
        if (!el) { return; }
        var rel = e.relatedTarget;
        if (!rel || !el.contains(rel)) { hideActorCard(); }
      });
      result.addEventListener('focusin', function (e) {
        var el = e.target.closest('[data-node-id]');
        if (!el) { return; }
        var r = el.getBoundingClientRect();
        showActorCard(el.getAttribute('data-node-id'), r.left + r.width / 2, r.bottom);
      });
      result.addEventListener('focusout', function (e) {
        if (e.target.closest('[data-node-id]')) { hideActorCard(); }
      });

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
        var low = s.toLowerCase();
        return (low.indexOf('https://') === 0 || low.indexOf('http://') === 0) ? s : '#';
      }

      function shortName(id) {
        var parts = String(id).split('/');
        return parts[parts.length - 1] || id;
      }

      function render(data) {
        var suggestions = data.suggestions || [];
        var nodes = data.nodes || [];

        nodeLookup = {};
        nodes.forEach(function (n) { nodeLookup[n.id] = n; });
        suggLookup = {};
        suggestions.forEach(function (s, idxS) { suggLookup[s.actor] = idxS + 1; });
        hideActorCard();

        var html = '';

        html += '<div class="graph-hdr">' +
                '<h2>Graph for ' + esc(shortName(data.personOfInterest)) + '</h2>' +
                '<button type="button" id="refresh-crawl" class="refresh-btn" data-actor="' +
                esc(data.personOfInterest) + '">Queue fresh crawl</button>' +
                '</div>';

        html += '<div class="stats">';
        html += '<div class="stat"><div class="n">' + nodes.length + '</div><div class="l">actors</div></div>';
        html += '<div class="stat"><div class="n">' + (data.edges || []).length + '</div><div class="l">edges</div></div>';
        html += '<div class="stat"><div class="n">' + suggestions.length + '</div><div class="l">suggestions</div></div>';
        html += '</div>';

        if (data.note) {
          html += '<div class="note-banner">' + esc(data.note) + '</div>';
        }

        // The graph comes first: it is the thing being asked for. The ranked
        // list and the actor pills are readings of it, not the other way round.
        html += '<h2>Graph</h2>';
        html += '<div class="graph-bar">' +
                '<div class="graph-legend">' +
                '<span><i style="background:var(--accent)"></i>Seed</span>' +
                '<span><i style="background:var(--followed)"></i>Followed</span>' +
                '<span><i style="background:var(--good)"></i>Suggested</span>' +
                '<span><i style="background:var(--node)"></i>Neighbour</span>' +
                '</div>' +
                '<div class="graph-controls" aria-label="Graph zoom controls">' +
                '<button type="button" id="graph-zoom-out" title="Zoom out" aria-label="Zoom out">&minus;</button>' +
                '<span id="graph-zoom-pct" class="graph-zoom-pct">100%</span>' +
                '<button type="button" id="graph-zoom-in" title="Zoom in" aria-label="Zoom in">+</button>' +
                '<button type="button" id="graph-zoom-reset" title="Reset zoom and pan">Reset</button>' +
                '</div>' +
                '</div>';
        html += '<div id="graph-wrap" class="graph-wrap"><svg id="graph" role="img" aria-label="Neighbourhood graph"></svg></div>';

        html += '<h2 style="margin-top:26px">Top ' + suggestions.length + ' suggestions</h2>';

        if (suggestions.length === 0) {
          var emptyMsg = data.note || 'This neighbourhood is too small to rank, or everyone is already followed.';
          html += '<div class="empty"><strong>No suggestions</strong>' + esc(emptyMsg) + '</div>';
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
            // A handle alone does not tell you whether to follow someone, so the
            // card carries the same content summary the graph's hover card shows.
            var summary = s.summary || (nodeLookup[s.actor] && nodeLookup[s.actor].inclination) || '';
            if (summary) {
              html += '<p class="summary">' + esc(summary) + '</p>';
            }
            if (s.reasons && s.reasons.length) {
              html += '<ul>';
              s.reasons.forEach(function (r) { html += '<li>' + esc(r) + '</li>'; });
              html += '</ul>';
            }
            html += '</div>';
          });
        }

        html += '<h2 style="margin-top:26px">Actors in the neighbourhood</h2>';

        var suggRank = {};
        suggestions.forEach(function (s, idxS) {
          suggRank[s.actor] = (typeof s.confidence === 'number') ? s.confidence : (suggestions.length - idxS);
        });

        var nonSeed = nodes.filter(function (n) { return !n.seed; }).slice();
        nonSeed.sort(function (a, b) {
          var qa = (typeof a.quality === 'number') ? a.quality : (suggRank[a.id] || 0);
          var qb = (typeof b.quality === 'number') ? b.quality : (suggRank[b.id] || 0);
          if (qb !== qa) { return qb - qa; }
          return String(a.id).localeCompare(String(b.id));
        });

        var nLen = nonSeed.length;
        var top10Cut = nLen > 0 ? Math.max(1, Math.ceil(nLen * 0.10)) : 0;
        var top30Cut = nLen > 0 ? Math.max(top10Cut, Math.ceil(nLen * 0.30)) : 0;

        var clusters = [
          { key: 'top_10', label: 'Top 10%', cls: 'top10', items: [] },
          { key: 'next_20', label: 'Next 20%', cls: 'next20', items: [] },
          { key: 'others', label: 'Others', cls: '', items: [] }
        ];

        nonSeed.forEach(function (n, idxN) {
          var c = n.cluster;
          if (c === 'top_10' || (!c && idxN < top10Cut)) {
            clusters[0].items.push(n);
          } else if (c === 'next_20' || (!c && idxN < top30Cut)) {
            clusters[1].items.push(n);
          } else {
            clusters[2].items.push(n);
          }
        });

        clusters.forEach(function (cl) {
          if (cl.items.length === 0) { return; }
          html += '<div class="cluster-group">';
          html += '<div class="cluster-label">' + esc(cl.label) + ' (' + cl.items.length + ')</div>';
          cl.items.slice(0, 60).forEach(function (n) {
            var extraCls = n.followed ? ' followed' : (cl.cls ? ' ' + cl.cls : '');
            if (approvedSet[n.id]) { extraCls += ' approved'; }
            html += '<span class="node' + extraCls + '" data-node-id="' + esc(n.id) + '">' +
              '<a href="' + esc(safeHref(n.id)) + '" target="_blank" rel="noopener" style="color:inherit;text-decoration:none">' +
              esc(shortName(n.id)) + '</a>' +
              approveButton(n.id) +
              '</span>';
          });
          html += '</div>';
        });

        html += '<div class="approved-box" id="approved-box"></div>';

        result.innerHTML = html;
        drawGraph(data);
        renderApprovedBox();

        var refreshBtn = document.getElementById('refresh-crawl');
        if (refreshBtn) {
          refreshBtn.addEventListener('click', function () {
            var actor = refreshBtn.getAttribute('data-actor');
            refreshBtn.disabled = true;
            refreshBtn.textContent = 'Queueing…';
            fetch('/v1/crawl', {
              method: 'POST',
              headers: { 'content-type': 'application/json', accept: 'application/json' },
              body: JSON.stringify({ actor: actor })
            })
              .then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
              .then(function (r) {
                if (r.s === 202) {
                  showStatus('ok', (r.b && r.b.message) || 'Crawl queued.');
                  refreshBtn.textContent = 'Crawl queued';
                } else {
                  showStatus('warn', (r.b && r.b.message) || 'Could not queue crawl.');
                  refreshBtn.disabled = false;
                  refreshBtn.textContent = 'Queue fresh crawl';
                }
              })
              .catch(function () {
                showStatus('err', 'Could not reach the server.');
                refreshBtn.disabled = false;
                refreshBtn.textContent = 'Queue fresh crawl';
              });
          });
        }
      }

      var graphCleanup = null;

      // Fruchterman-Reingold force-directed layout in plain SVG with cooling
      // temperature, overlap separation, bounding-box auto-fit, and interactive
      // viewBox zoom/pan so dense neighbourhoods remain readable.
      function drawGraph(data) {
        if (graphCleanup) { graphCleanup(); graphCleanup = null; }
        var svg = document.getElementById('graph');
        if (!svg) { return; }

        var nodes = (data.nodes || []).slice(0, 120);
        var nodeSet = {};
        nodes.forEach(function (n) { nodeSet[n.id] = true; });
        var edges = (data.edges || []).filter(function (e) {
          return nodeSet[e.from] && nodeSet[e.to];
        });

        if (nodes.length === 0) {
          svg.outerHTML = '<div class="empty">No actors to draw.</div>';
          return;
        }

        var suggSet = {};
        (data.suggestions || []).forEach(function (s, idxS) { suggSet[s.actor] = idxS + 1; });

        var followedSet = {};
        nodes.forEach(function (n) { if (n.followed) { followedSet[n.id] = true; } });
        edges.forEach(function (e) {
          if (e.from === data.personOfInterest && e.to !== data.personOfInterest) {
            followedSet[e.to] = true;
          }
        });

        var W = svg.parentNode.clientWidth || 720;
        var H = 500;
        svg.setAttribute('viewBox', '0 0 ' + W + ' ' + H);
        svg.setAttribute('width', '100%');
        svg.setAttribute('height', H);

        var idx = {};
        var pts = nodes.map(function (n, i) {
          idx[n.id] = i;
          var isSugg = !!suggSet[n.id];
          var isFollowed = !n.seed && !!followedSet[n.id];
          var rNode = n.seed ? 11 : (isSugg ? 7.5 : (isFollowed ? 6.5 : 5));
          // Deterministic start: seed at centre, neighbours on concentric rings.
          if (n.seed) {
            return { x: W / 2, y: H / 2, n: n, r: rNode };
          }
          var a = (i / Math.max(nodes.length - 1, 1)) * Math.PI * 2;
          var rad = Math.min(W, H) * (0.22 + (i % 3) * 0.09);
          return { x: W / 2 + Math.cos(a) * rad, y: H / 2 + Math.sin(a) * rad, n: n, r: rNode };
        });

        var links = edges.map(function (e) {
          return { a: idx[e.from], b: idx[e.to] };
        }).filter(function (l) { return l.a !== undefined && l.b !== undefined && l.a !== l.b; });

        var deg = new Array(pts.length);
        for (var di = 0; di < pts.length; di++) { deg[di] = 0; }
        for (var dl = 0; dl < links.length; dl++) {
          deg[links[dl].a]++;
          deg[links[dl].b]++;
        }

        var area = W * H;
        var k = Math.sqrt(area / Math.max(pts.length, 1)) * 0.85;
        var iters = 160;
        var tempStart = Math.min(W, H) / 6;

        for (var iter = 0; iter < iters; iter++) {
          var fx = new Array(pts.length);
          var fy = new Array(pts.length);
          var i, j, dx, dy, d;

          for (i = 0; i < pts.length; i++) { fx[i] = 0; fy[i] = 0; }

          // Pairwise repulsion.
          for (i = 0; i < pts.length; i++) {
            for (j = i + 1; j < pts.length; j++) {
              dx = pts[i].x - pts[j].x;
              dy = pts[i].y - pts[j].y;
              d = Math.sqrt(dx * dx + dy * dy) || 0.5;
              var rep = (k * k) / d;
              var rx = (dx / d) * rep;
              var ry = (dy / d) * rep;
              fx[i] += rx; fy[i] += ry;
              fx[j] -= rx; fy[j] -= ry;
            }
          }

          // Edge attraction (softer than raw FR so dense hubs stay spread out).
          for (i = 0; i < links.length; i++) {
            var li = links[i];
            dx = pts[li.a].x - pts[li.b].x;
            dy = pts[li.a].y - pts[li.b].y;
            d = Math.sqrt(dx * dx + dy * dy) || 0.5;
            var att = (d * d) / (k * 1.6);
            var ax = (dx / d) * att;
            var ay = (dy / d) * att;
            fx[li.a] -= ax; fy[li.a] -= ay;
            fx[li.b] += ax; fy[li.b] += ay;
          }

          // Centre gravity: stronger on isolated nodes so they do not blow up
          // the bounding box and crush the connected core.
          for (i = 0; i < pts.length; i++) {
            var grav = deg[i] === 0 ? 0.35 : 0.06;
            fx[i] += (W / 2 - pts[i].x) * grav;
            fy[i] += (H / 2 - pts[i].y) * grav;
          }

          // Simulated annealing step clamp.
          var temp = Math.max(1.0, tempStart * (1 - iter / iters));
          for (i = 0; i < pts.length; i++) {
            var disp = Math.sqrt(fx[i] * fx[i] + fy[i] * fy[i]) || 0.001;
            var step = Math.min(disp, temp);
            pts[i].x += (fx[i] / disp) * step;
            pts[i].y += (fy[i] / disp) * step;
          }
        }

        function fitPoints() {
          var minX = Infinity, maxX = -Infinity, minY = Infinity, maxY = -Infinity;
          for (var m = 0; m < pts.length; m++) {
            if (pts[m].x < minX) { minX = pts[m].x; }
            if (pts[m].x > maxX) { maxX = pts[m].x; }
            if (pts[m].y < minY) { minY = pts[m].y; }
            if (pts[m].y > maxY) { maxY = pts[m].y; }
          }
          var pad = 44;
          var spanX = Math.max(maxX - minX, 1);
          var spanY = Math.max(maxY - minY, 1);
          var scale = Math.min((W - pad * 2) / spanX, (H - pad * 2) / spanY);
          if (pts.length === 1) { scale = 1; }
          var cx = (minX + maxX) / 2;
          var cy = (minY + maxY) / 2;
          for (var u = 0; u < pts.length; u++) {
            pts[u].x = W / 2 + (pts[u].x - cx) * scale;
            pts[u].y = H / 2 + (pts[u].y - cy) * scale;
          }
        }

        fitPoints();

        // Short collision-separation pass so nodes in dense hubs stay clickable.
        for (var col = 0; col < 24; col++) {
          var moved = false;
          for (var ci = 0; ci < pts.length; ci++) {
            for (var cj = ci + 1; cj < pts.length; cj++) {
              var cdx = pts[ci].x - pts[cj].x;
              var cdy = pts[ci].y - pts[cj].y;
              var cd = Math.sqrt(cdx * cdx + cdy * cdy) || 0.01;
              var minD = pts[ci].r + pts[cj].r + 5;
              if (cd < minD) {
                var push = (minD - cd) * 0.5;
                var px = (cdx / cd) * push;
                var py = (cdy / cd) * push;
                pts[ci].x += px; pts[ci].y += py;
                pts[cj].x -= px; pts[cj].y -= py;
                moved = true;
              }
            }
          }
          if (!moved) { break; }
        }

        fitPoints();

        var parts = [];

        links.forEach(function (l) {
          parts.push('<line x1="' + pts[l.a].x.toFixed(1) + '" y1="' + pts[l.a].y.toFixed(1) +
            '" x2="' + pts[l.b].x.toFixed(1) + '" y2="' + pts[l.b].y.toFixed(1) +
            '" stroke="var(--edge)" stroke-width="1.2" opacity="0.65"/>');
        });

        pts.forEach(function (p) {
          var isSugg = !!suggSet[p.n.id];
          var isFollowed = !p.n.seed && !!followedSet[p.n.id];
          var fill = p.n.seed
            ? 'var(--accent)'
            : (isFollowed ? 'var(--followed)' : (isSugg ? 'var(--good)' : 'var(--node)'));
          var stroke = p.n.seed
            ? ' stroke="#ffffff" stroke-width="2"'
            : ((isSugg || isFollowed) ? ' stroke="#0b0d10" stroke-width="1.5"' : '');
          parts.push('<a class="graph-node" data-node-id="' + esc(p.n.id) + '" href="' + esc(safeHref(p.n.id)) + '" target="_blank" rel="noopener">');
          parts.push('<circle cx="' + p.x.toFixed(1) + '" cy="' + p.y.toFixed(1) + '" r="' + p.r +
            '" fill="' + fill + '"' + stroke + '></circle>');
          parts.push('</a>');
        });

        svg.innerHTML = parts.join('');

        // Interactive SVG viewBox zoom & pan.
        var wrap = document.getElementById('graph-wrap');
        var pctEl = document.getElementById('graph-zoom-pct');
        var btnIn = document.getElementById('graph-zoom-in');
        var btnOut = document.getElementById('graph-zoom-out');
        var btnReset = document.getElementById('graph-zoom-reset');
        var vb = { x: 0, y: 0, w: W, h: H };
        var minZoom = 0.5;
        var maxZoom = 12;

        function applyViewBox() {
          svg.setAttribute('viewBox', vb.x.toFixed(2) + ' ' + vb.y.toFixed(2) + ' ' + vb.w.toFixed(2) + ' ' + vb.h.toFixed(2));
          if (pctEl) { pctEl.textContent = Math.round((W / vb.w) * 100) + '%'; }
        }

        function zoomAt(factor, clientX, clientY) {
          var rect = svg.getBoundingClientRect();
          if (!rect.width || !rect.height) { return; }
          var relX = (clientX - rect.left) / rect.width;
          var relY = (clientY - rect.top) / rect.height;
          var newW = Math.min(W / minZoom, Math.max(W / maxZoom, vb.w / factor));
          var newH = newW * (H / W);
          vb.x = vb.x + (vb.w - newW) * relX;
          vb.y = vb.y + (vb.h - newH) * relY;
          vb.w = newW;
          vb.h = newH;
          applyViewBox();
        }

        function zoomCenter(factor) {
          var rect = svg.getBoundingClientRect();
          zoomAt(factor, rect.left + rect.width / 2, rect.top + rect.height / 2);
        }

        function resetView() {
          vb = { x: 0, y: 0, w: W, h: H };
          applyViewBox();
        }

        function onWheel(e) {
          e.preventDefault();
          var factor = e.deltaY < 0 ? 1.25 : 0.8;
          zoomAt(factor, e.clientX, e.clientY);
        }

        var panActive = false;
        var panDragged = false;
        var suppressClick = false;
        var panStartX = 0, panStartY = 0, panVbX = 0, panVbY = 0;

        function onPointerDown(e) {
          if (e.button !== 0) { return; }
          panActive = true;
          panDragged = false;
          panStartX = e.clientX;
          panStartY = e.clientY;
          panVbX = vb.x;
          panVbY = vb.y;
        }

        function onPointerMove(e) {
          if (!panActive) { return; }
          var dx = e.clientX - panStartX;
          var dy = e.clientY - panStartY;
          if (!panDragged && (dx * dx + dy * dy) > 16) {
            panDragged = true;
            if (wrap) { wrap.classList.add('grabbing'); }
            hideActorCard();
          }
          if (!panDragged) { return; }
          var rect = svg.getBoundingClientRect();
          if (!rect.width || !rect.height) { return; }
          vb.x = panVbX - dx * (vb.w / rect.width);
          vb.y = panVbY - dy * (vb.h / rect.height);
          applyViewBox();
        }

        function onPointerUp() {
          if (!panActive) { return; }
          panActive = false;
          if (wrap) { wrap.classList.remove('grabbing'); }
          if (panDragged) {
            suppressClick = true;
            setTimeout(function () { suppressClick = false; }, 0);
          }
        }

        function onSvgClick(e) {
          if (suppressClick) {
            e.preventDefault();
            e.stopPropagation();
            suppressClick = false;
          }
        }

        svg.addEventListener('wheel', onWheel, { passive: false });
        svg.addEventListener('pointerdown', onPointerDown);
        svg.addEventListener('dblclick', resetView);
        svg.addEventListener('click', onSvgClick, true);
        window.addEventListener('pointermove', onPointerMove);
        window.addEventListener('pointerup', onPointerUp);
        window.addEventListener('pointercancel', onPointerUp);

        if (btnIn) { btnIn.addEventListener('click', function () { zoomCenter(1.35); }); }
        if (btnOut) { btnOut.addEventListener('click', function () { zoomCenter(1 / 1.35); }); }
        if (btnReset) { btnReset.addEventListener('click', resetView); }

        graphCleanup = function () {
          window.removeEventListener('pointermove', onPointerMove);
          window.removeEventListener('pointerup', onPointerUp);
          window.removeEventListener('pointercancel', onPointerUp);
        };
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
        setCookie('amic_last_poi', apId, 365);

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
      var histBox = document.getElementById('hist-box');
      var histList = document.getElementById('hist-list');

      function loadHistory() {
        if (!authCsrf) { return; }
        fetch('/v1/me/history?limit=8&unique=true', { headers: { accept: 'application/json' } })
          .then(function (r) { return r.json(); })
          .then(function (d) {
            var raw = d.items || [];
            var seen = {};
            var items = [];
            raw.forEach(function (h) {
              var label = h.label || shortName(h.query);
              var key = String(label || h.query || '').toLowerCase();
              if (!key || seen[key]) { return; }
              seen[key] = true;
              items.push({ query: h.query, label: label });
            });
            if (items.length === 0) { histBox.className = 'hist-box'; return; }
            histBox.className = 'hist-box show';
            histList.innerHTML = items.map(function (h) {
              return '<button type="button" class="hist-item" data-q="' + esc(h.query) +
                '" title="' + esc(h.query) + '">' + esc(h.label) + '</button>';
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

      // Home quick Fediverse sign-in card.
      var homeFediForm = document.getElementById('home-fedi-form');
      var homeFediBtn = document.getElementById('home-fedi-btn');
      var homeFediStatus = document.getElementById('home-fedi-status');
      var loginCard = document.getElementById('login-card');

      if (homeFediForm) {
        homeFediForm.addEventListener('submit', function (e) {
          e.preventDefault();
          homeFediBtn.disabled = true;
          homeFediBtn.textContent = 'Connecting…';
          fetch('/v1/auth/fediverse/start', {
            method: 'POST',
            headers: { 'content-type': 'application/json', accept: 'application/json' },
            body: JSON.stringify({
              instance: document.getElementById('home-fedi-instance').value.trim(),
              return_to: '/'
            })
          })
            .then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
            .then(function (r) {
              if (r.s === 200 && r.b && r.b.authorize_url) {
                window.location.href = r.b.authorize_url;
              } else {
                homeFediStatus.className = 'status show err';
                homeFediStatus.textContent = (r.b && r.b.message) || 'Could not start Fediverse sign-in.';
                homeFediBtn.disabled = false;
                homeFediBtn.textContent = 'Sign in';
              }
            })
            .catch(function () {
              homeFediStatus.className = 'status show err';
              homeFediStatus.textContent = 'Could not reach the server.';
              homeFediBtn.disabled = false;
              homeFediBtn.textContent = 'Sign in';
            });
        });
      }

      // Persist last used Person of interest in a cookie across sessions.
      function getCookie(name) {
        var prefix = name + '=';
        var parts = document.cookie ? document.cookie.split(';') : [];
        for (var i = 0; i < parts.length; i++) {
          var c = parts[i].trim();
          if (c.indexOf(prefix) === 0) {
            try { return decodeURIComponent(c.slice(prefix.length)); } catch (_) { return ''; }
          }
        }
        return '';
      }

      function setCookie(name, value, days) {
        var maxAge = (days || 365) * 86400;
        document.cookie = name + '=' + encodeURIComponent(value) + '; path=/; max-age=' + maxAge + '; SameSite=Lax';
      }

      var initial = new URLSearchParams(window.location.search).get('actor');
      var savedPoi = getCookie('amic_last_poi');
      if (!initial && savedPoi) {
        apInput.value = savedPoi;
      }

      fetch('/v1/me', { headers: { accept: 'application/json' } })
        .then(function (r) { return r.json(); })
        .then(function (d) {
          if (d.authenticated && d.user) {
            authCsrf = d.csrf_token || '';
            var acct = document.getElementById('nav-account');
            acct.textContent = d.user.handle || ('@' + d.user.username);
            acct.style.display = '';
            if (d.user.role === 'admin') { document.getElementById('nav-admin').style.display = ''; }
            document.getElementById('nav-login').style.display = 'none';
            document.getElementById('nav-register').style.display = 'none';
            if (loginCard) { loginCard.style.display = 'none'; }
            if (!initial && !savedPoi && d.user.handle) {
              apInput.value = d.user.handle;
            }
            var lout = document.getElementById('nav-logout');
            lout.style.display = '';
            lout.addEventListener('click', function () {
              fetch('/v1/auth/logout', { method: 'POST', headers: { 'x-csrf-token': authCsrf } })
                .then(function () { window.location.reload(); });
            });
            loadHistory();
            loadApproved();
          }
        })
        .catch(function () {});

      // `?actor=<ap_id>` loads that graph on page load, so a result can be
      // linked to, bookmarked, or captured without a manual click.
      if (initial) {
        document.getElementById('ap-id').value = initial;
        form.dispatchEvent(new Event('submit'));
      }
    })();
    """
  end
end
