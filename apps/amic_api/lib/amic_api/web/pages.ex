defmodule AmicApi.Web.Pages do
  @moduledoc """
  Self-contained server-rendered HTML pages for local Fediverse registration,
  sign-in, user account/history/federation, public user profiles, and the
  dedicated instance admin approval & invite-code panel.
  """

  defp base_css do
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
      padding: 18px 32px;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 16px;
      background: var(--panel);
      flex-wrap: wrap;
    }
    header .brand { display: flex; align-items: center; gap: 12px; }
    header .logo { width: 28px; height: 28px; display: block; flex-shrink: 0; }
    header h1 { font-size: 19px; margin: 0; font-weight: 600; }
    header h1 a { color: var(--text); text-decoration: none; }
    header .tag { color: var(--muted); font-size: 13px; }
    nav { display: flex; align-items: center; gap: 14px; font-size: 13px; flex-wrap: wrap; }
    nav a, nav button.link {
      color: var(--muted); text-decoration: none; background: none; border: none;
      padding: 0; font: inherit; cursor: pointer; width: auto;
    }
    nav a:hover, nav button.link:hover { color: var(--text); }
    nav a.active { color: var(--accent); font-weight: 600; }
    main { max-width: 960px; margin: 0 auto; padding: 32px; }
    main.narrow { max-width: 480px; }
    .panel {
      background: var(--panel);
      border: 1px solid var(--border);
      border-radius: var(--radius);
      padding: 24px;
      margin-bottom: 20px;
    }
    .panel h2 {
      font-size: 13px;
      text-transform: uppercase;
      letter-spacing: 0.08em;
      color: var(--muted);
      margin: 0 0 16px;
      font-weight: 600;
    }
    label { display: block; font-size: 13px; color: var(--muted); margin-bottom: 6px; font-weight: 500; }
    input[type="text"], input[type="password"], input[type="number"], textarea {
      width: 100%;
      background: var(--bg);
      border: 1px solid var(--border);
      border-radius: 8px;
      color: var(--text);
      padding: 10px 12px;
      font-size: 14px;
      font-family: inherit;
    }
    textarea { min-height: 84px; resize: vertical; }
    input.mono { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }
    input:focus, textarea:focus {
      outline: none;
      border-color: var(--accent);
      box-shadow: 0 0 0 3px var(--accent-dim);
    }
    .field { margin-bottom: 16px; }
    .row { display: grid; grid-template-columns: 1fr 1fr; gap: 12px; }
    button {
      background: var(--accent);
      color: #04101f;
      border: none;
      border-radius: 8px;
      padding: 10px 16px;
      font-size: 14px;
      font-weight: 600;
      cursor: pointer;
    }
    button.full { width: 100%; }
    button.sec { background: var(--panel-2); color: var(--text); border: 1px solid var(--border); }
    button.good { background: var(--good); color: #04101f; }
    button.bad { background: rgba(248,81,73,.15); color: #ffb3ae; border: 1px solid rgba(248,81,73,.4); }
    button.sm { padding: 6px 11px; font-size: 12px; }
    button:disabled { opacity: .55; cursor: not-allowed; }
    .hint { font-size: 12px; color: var(--muted); margin-top: 8px; line-height: 1.5; }
    .status { margin-top: 14px; font-size: 13px; padding: 11px 14px; border-radius: 8px; display: none; }
    .status.show { display: block; }
    .status.err { background: rgba(248,81,73,.1); border: 1px solid rgba(248,81,73,.35); color: #ffb3ae; }
    .status.warn { background: rgba(210,153,34,.1); border: 1px solid rgba(210,153,34,.35); color: #f0c674; }
    .status.ok { background: rgba(63,185,80,.1); border: 1px solid rgba(63,185,80,.35); color: #7ee787; }
    .item {
      border: 1px solid var(--border);
      border-radius: 8px;
      padding: 12px 14px;
      margin-bottom: 10px;
      background: var(--panel-2);
      display: flex;
      justify-content: space-between;
      align-items: center;
      gap: 12px;
      flex-wrap: wrap;
    }
    .item .meta { font-size: 12px; color: var(--muted); }
    .item .code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 13px;
                  overflow: hidden; text-overflow: ellipsis; white-space: nowrap; max-width: 100%; display: inline-block; vertical-align: bottom; }
    .badge {
      display: inline-block;
      font-size: 11px;
      padding: 2px 8px;
      border-radius: 999px;
      border: 1px solid var(--border);
      color: var(--muted);
      text-transform: uppercase;
      letter-spacing: 0.04em;
    }
    .badge.active { border-color: rgba(63,185,80,.5); color: #7ee787; }
    .badge.pending { border-color: rgba(210,153,34,.5); color: #f0c674; }
    .badge.rejected, .badge.suspended { border-color: rgba(248,81,73,.5); color: #ffb3ae; }
    .actions { display: flex; gap: 8px; align-items: center; flex-wrap: wrap; }
    .empty { color: var(--muted); font-size: 13px; padding: 12px 0; }
    /* A note sits under the handle it annotates, inside the same row. */
    .note-input {
      width: 100%; margin-top: 8px; background: var(--bg); color: var(--text);
      border: 1px solid var(--border); border-radius: 6px; padding: 6px 9px;
      font-size: 12px;
    }
    .note-input:focus { outline: none; border-color: var(--accent); }
    a { color: var(--accent); }
    """
  end

  defp shell(title, active_nav, body_html, script_js, main_class, meta_opts) do
    path = Keyword.get(meta_opts, :path, "/")
    meta_description = Keyword.get(meta_opts, :description)

    meta_tags =
      AmicApi.Web.Meta.tags(
        title,
        path,
        if(meta_description, do: [description: meta_description], else: [])
      )

    """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="theme-color" content="#0b0d10">
    <title>#{escape_html(title)} — Amic</title>
    #{meta_tags}
    <link rel="icon" href="/favicon.ico" sizes="any">
    <link rel="icon" type="image/png" sizes="16x16" href="/static/favicon-16x16.png">
    <link rel="icon" type="image/png" sizes="32x32" href="/static/favicon-32x32.png">
    <link rel="icon" type="image/png" sizes="48x48" href="/static/favicon-48x48.png">
    <link rel="apple-touch-icon" sizes="180x180" href="/apple-touch-icon.png">
    <link rel="manifest" href="/site.webmanifest">
    <style>#{base_css()}</style>
    </head>
    <body>
    <header>
      <div class="brand">
        <a href="/"><img class="logo" src="/static/logo-64.png" srcset="/static/logo-64.png 1x, /static/logo-128.png 2x" width="28" height="28" alt="Amic"></a>
        <h1><a href="/">Amic</a></h1>
        <span class="tag">federated subscription suggestions</span>
      </div>
      <nav id="nav">
        <a href="/">Graph</a>
        <a href="/docs">Docs</a>
        <a href="/account" id="nav-account" class="#{nav_class(active_nav, :account)}" style="display:none">Account</a>
        <a href="/admin" id="nav-admin" class="#{nav_class(active_nav, :admin)}" style="display:none">Admin</a>
        <a href="/login" id="nav-login" class="#{nav_class(active_nav, :login)}">Sign in</a>
        <a href="/register" id="nav-register" class="#{nav_class(active_nav, :register)}">Register</a>
        <button type="button" id="nav-logout" class="link" style="display:none">Sign out</button>
      </nav>
    </header>
    <main class="#{main_class}">
    #{body_html}
    </main>
    <script>
    window.AmicAuth = (function () {
      var state = { authenticated: false, user: null, csrf: null };
      function updateNav() {
        var acct = document.getElementById('nav-account');
        var adm = document.getElementById('nav-admin');
        var lin = document.getElementById('nav-login');
        var reg = document.getElementById('nav-register');
        var lout = document.getElementById('nav-logout');
        if (state.authenticated && state.user) {
          if (acct) { acct.style.display = ''; acct.textContent = '@' + state.user.username; }
          if (adm) { adm.style.display = state.user.role === 'admin' ? '' : 'none'; }
          if (lin) { lin.style.display = 'none'; }
          if (reg) { reg.style.display = 'none'; }
          if (lout) { lout.style.display = ''; }
        } else {
          if (acct) { acct.style.display = 'none'; }
          if (adm) { adm.style.display = 'none'; }
          if (lin) { lin.style.display = ''; }
          if (reg) { reg.style.display = ''; }
          if (lout) { lout.style.display = 'none'; }
        }
      }
      var loutBtn = document.getElementById('nav-logout');
      if (loutBtn) {
        loutBtn.addEventListener('click', function () {
          fetch('/v1/auth/logout', { method: 'POST', headers: { 'x-csrf-token': state.csrf || '' } })
            .then(function () { window.location.href = '/'; });
        });
      }
      var ready = fetch('/v1/me', { headers: { accept: 'application/json' } })
        .then(function (r) { return r.json(); })
        .then(function (d) {
          state.authenticated = !!d.authenticated;
          state.user = d.user || null;
          state.csrf = d.csrf_token || null;
          state.raw = d;
          updateNav();
          return state;
        })
        .catch(function () { updateNav(); return state; });
      return { ready: ready, state: state };
    })();
    function esc(s) {
      return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
        return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
      });
    }
    #{script_js}
    </script>
    </body>
    </html>
    """
  end

  @spec login_html() :: String.t()
  def login_html do
    body = """
    <section class="panel">
      <h2>Sign in with your Fediverse account</h2>
      <form id="fedi-form">
        <div class="field">
          <label for="fedi-instance">Fediverse instance or handle</label>
          <input id="fedi-instance" name="instance" type="text" class="mono" required
                 placeholder="mastodon.social or @you@mastodon.social">
          <p class="hint">
            Works transparently with Mastodon, Pleroma, Akkoma, GoToSocial, Pixelfed, and
            other Mastodon-compatible instances. Amic requests read-only access to verify
            your identity and keep your follows and latest 100 public posts synced daily
            (stored encrypted at rest; you can disable sync and wipe the token anytime from Account).
          </p>
        </div>
        <button id="fedi-submit" type="submit" class="full">Continue with Fediverse</button>
        <div id="fedi-status" class="status"></div>
      </form>
    </section>

    <section class="panel">
      <h2>Or sign in with a local Amic account</h2>
      <form id="login-form">
        <div class="field">
          <label for="username">Username</label>
          <input id="username" name="username" type="text" class="mono" required autocomplete="username">
        </div>
        <div class="field">
          <label for="password">Password</label>
          <input id="password" name="password" type="password" required autocomplete="current-password">
        </div>
        <button type="submit" class="full sec">Sign in</button>
        <div id="status" class="status"></div>
        <p class="hint">Need a local account on this node? <a href="/register">Register here</a>.</p>
      </form>
    </section>
    """

    js = """
    (function () {
      var fediForm = document.getElementById('fedi-form');
      var fediBtn = document.getElementById('fedi-submit');
      var fediStatus = document.getElementById('fedi-status');
      var form = document.getElementById('login-form');
      var status = document.getElementById('status');

      function show(el, kind, msg) { el.className = 'status show ' + kind; el.textContent = msg; }

      var searchParams = new URLSearchParams(window.location.search);
      var errParam = searchParams.get('error');
      if (errParam) { show(fediStatus, 'err', errParam); }
      var rawReturnTo = searchParams.get('return_to') || '';
      var safeReturnTo = (rawReturnTo.startsWith('/') && !rawReturnTo.startsWith('//')) ? rawReturnTo : '';

      fediForm.addEventListener('submit', function (e) {
        e.preventDefault();
        fediBtn.disabled = true;
        fediBtn.textContent = 'Connecting to instance…';
        fetch('/v1/auth/fediverse/start', {
          method: 'POST',
          headers: { 'content-type': 'application/json', accept: 'application/json' },
          body: JSON.stringify({
            instance: document.getElementById('fedi-instance').value.trim(),
            return_to: safeReturnTo || '/account'
          })
        })
          .then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
          .then(function (r) {
            if (r.s === 200 && r.b && r.b.authorize_url) {
              window.location.href = r.b.authorize_url;
            } else {
              show(fediStatus, 'err', (r.b && r.b.message) || 'Could not start Fediverse sign-in.');
              fediBtn.disabled = false;
              fediBtn.textContent = 'Continue with Fediverse';
            }
          })
          .catch(function () {
            show(fediStatus, 'err', 'Could not reach the server.');
            fediBtn.disabled = false;
            fediBtn.textContent = 'Continue with Fediverse';
          });
      });

      form.addEventListener('submit', function (e) {
        e.preventDefault();
        fetch('/v1/auth/login', {
          method: 'POST',
          headers: { 'content-type': 'application/json', accept: 'application/json' },
          body: JSON.stringify({
            username: document.getElementById('username').value.trim(),
            password: document.getElementById('password').value
          })
        })
          .then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
          .then(function (r) {
            if (r.s === 200) {
              window.location.href = safeReturnTo || ((r.b.user && r.b.user.role === 'admin') ? '/admin' : '/account');
            } else {
              show(status, r.s === 403 ? 'warn' : 'err', (r.b && r.b.message) || 'Sign in failed.');
            }
          })
          .catch(function () { show(status, 'err', 'Could not reach the server.'); });
      });
    })();
    """

    shell("Sign in", :login, body, js, "narrow",
      path: "/login",
      description:
        "Sign in to Amic with your Fediverse account, or with a local account on this node."
    )
  end

  @spec register_html() :: String.t()
  def register_html do
    body = """
    <section class="panel">
      <h2>Register a Fediverse account</h2>
      <form id="register-form">
        <div class="field">
          <label for="username">Username</label>
          <input id="username" name="username" type="text" class="mono" required autocomplete="username" placeholder="alice">
          <p class="hint">3–30 lowercase letters, digits, or underscores. Your Fediverse handle will be <code>@username@this-host</code>.</p>
        </div>
        <div class="field">
          <label for="display-name">Display name (optional)</label>
          <input id="display-name" name="display_name" type="text" placeholder="Alice">
        </div>
        <div class="field">
          <label for="password">Password</label>
          <input id="password" name="password" type="password" required minlength="10" autocomplete="new-password">
          <p class="hint">At least 10 characters.</p>
        </div>
        <div class="field">
          <label for="invite-code">Invite code (optional)</label>
          <input id="invite-code" name="invite_code" type="text" class="mono" placeholder="amic-...">
          <p class="hint">With a valid invite code, your account is activated immediately. Without one, your registration is queued for admin approval.</p>
        </div>
        <div class="field">
          <label for="note">Note for the admin (optional, when no invite code)</label>
          <textarea id="note" name="note" placeholder="Tell the admin why you'd like to join"></textarea>
        </div>
        <button type="submit" class="full">Create account</button>
        <div id="status" class="status"></div>
        <p class="hint">Already registered? <a href="/login">Sign in</a>.</p>
      </form>
    </section>
    """

    js = """
    (function () {
      var form = document.getElementById('register-form');
      var status = document.getElementById('status');
      function show(kind, msg) { status.className = 'status show ' + kind; status.textContent = msg; }
      form.addEventListener('submit', function (e) {
        e.preventDefault();
        fetch('/v1/auth/register', {
          method: 'POST',
          headers: { 'content-type': 'application/json', accept: 'application/json' },
          body: JSON.stringify({
            username: document.getElementById('username').value.trim(),
            display_name: document.getElementById('display-name').value.trim(),
            password: document.getElementById('password').value,
            invite_code: document.getElementById('invite-code').value.trim(),
            note: document.getElementById('note').value.trim()
          })
        })
          .then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
          .then(function (r) {
            if (r.s === 201) {
              show('ok', r.b.message || 'Account activated!');
              setTimeout(function () { window.location.href = '/account'; }, 600);
            } else if (r.s === 202) {
              show('warn', r.b.message || 'Registration pending admin approval.');
              form.reset();
            } else {
              show('err', (r.b && r.b.message) || 'Registration failed.');
            }
          })
          .catch(function () { show('err', 'Could not reach the server.'); });
      });
    })();
    """

    shell("Register", :register, body, js, "narrow",
      path: "/register",
      description:
        "Register an account on this Amic node and get a Fediverse handle at this host."
    )
  end

  @spec account_html() :: String.t()
  def account_html do
    body = """
    <div id="auth-gate" class="panel" style="display:none">
      <h2>Sign in required</h2>
      <p class="hint">Please <a href="/login">sign in</a> or <a href="/register">register</a> to view your Fediverse identity, history, and bookmarks.</p>
    </div>

    <div id="account-app" style="display:none">
      <section class="panel">
        <h2>Your Fediverse Identity</h2>
        <div id="identity-info"></div>
        <form id="profile-form" style="margin-top:16px">
          <div class="row">
            <div class="field">
              <label for="p-name">Display name</label>
              <input id="p-name" type="text">
            </div>
            <div class="field">
              <label for="p-bio">Bio</label>
              <input id="p-bio" type="text">
            </div>
          </div>
          <button type="submit" class="sm">Save profile</button>
          <div id="profile-status" class="status"></div>
        </form>
      </section>

      <section class="panel" id="sync-panel" style="display:none">
        <h2>Live Daily Self-Import</h2>
        <div id="sync-info"></div>
        <div class="actions" style="margin-top:10px">
          <button type="button" id="sync-now-btn" class="sm">Sync now</button>
          <button type="button" id="sync-disable-btn" class="bad sm">Disable &amp; delete token</button>
        </div>
        <div id="sync-status" class="status"></div>
      </section>

      <section class="panel">
        <h2>Publish a Fediverse Note</h2>
        <form id="note-form">
          <div class="field">
            <textarea id="note-content" placeholder="Share a public ActivityPub note with your followers…"></textarea>
          </div>
          <button type="submit" class="sm">Publish note</button>
          <div id="note-status" class="status"></div>
        </form>
        <div id="notes-list" style="margin-top:14px"></div>
      </section>

      <section class="panel">
        <h2>Follow a Remote Fediverse Actor</h2>
        <form id="follow-form" style="display:flex;gap:10px;align-items:center">
          <input id="follow-actor" type="text" class="mono" placeholder="https://mastodon.social/users/alice or @alice@mastodon.social">
          <button type="submit" class="sm">Follow</button>
        </form>
        <div id="follow-status" class="status"></div>
        <div id="follows-list" style="margin-top:14px"></div>
      </section>

      <section class="panel">
        <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:12px;gap:10px;flex-wrap:wrap">
          <h2 style="margin:0">Approved Suggestions</h2>
          <div class="actions">
            <button type="button" id="approved-export" class="sec sm">Export JSON</button>
          </div>
        </div>
        <p class="hint">
          Suggestions you approved on the graph page. This list is local to your account and
          nothing is sent to the approved actor's server. Notes are your own reminders — they
          are never published, and they travel with the export so they survive a move to
          another Amic server.
        </p>
        <form id="approved-add-form" style="display:flex;gap:10px;align-items:center;margin-top:12px">
          <input id="approved-add-actor" type="text" class="mono" placeholder="https://mastodon.social/users/alice or @alice@mastodon.social">
          <input id="approved-add-note" type="text" placeholder="Note (optional)">
          <button type="submit" class="sm">Add</button>
        </form>
        <div id="approved-list" style="margin-top:12px"></div>
        <div id="approved-status" class="status"></div>
      </section>

      <section class="panel">
        <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:12px">
          <h2 style="margin:0">History &amp; Bookmarks</h2>
          <button type="button" id="clear-history" class="sec sm">Clear history</button>
        </div>
        <div id="history-list"></div>
      </section>
    </div>
    """

    js = """
    (function () {
      var csrf = '';
      function show(id, kind, msg) {
        var el = document.getElementById(id);
        el.className = 'status show ' + kind;
        el.textContent = msg;
      }
      function loadAll() {
        fetch('/v1/me', { headers: { accept: 'application/json' } })
          .then(function (r) { return r.json(); })
          .then(function (d) {
            if (!d.authenticated) {
              document.getElementById('auth-gate').style.display = '';
              document.getElementById('account-app').style.display = 'none';
              return;
            }
            csrf = d.csrf_token || '';
            document.getElementById('auth-gate').style.display = 'none';
            document.getElementById('account-app').style.display = '';
            var u = d.user;
            document.getElementById('identity-info').innerHTML =
              '<div class="item"><div><div class="code">' + esc(u.handle) + '</div>' +
              '<div class="meta">Actor ID: <a href="' + esc(u.profile_url) + '">' + esc(u.actor_id) + '</a></div></div>' +
              '<span class="badge active">' + esc(u.status) + '</span></div>';
            document.getElementById('p-name').value = u.display_name || '';
            document.getElementById('p-bio').value = u.bio || '';

            var syncPanel = document.getElementById('sync-panel');
            if (u.auth_provider === 'fediverse') {
              syncPanel.style.display = '';
              var syncBadge = u.self_import_enabled
                ? '<span class="badge active">live daily sync</span>'
                : '<span class="badge pending">paused</span>';
              var lastSync = u.last_self_import_at ? ('Last synced: ' + esc(u.last_self_import_at)) : 'Not synced yet';
              var errLine = u.last_self_import_error ? (' · Error: ' + esc(u.last_self_import_error)) : '';
              document.getElementById('sync-info').innerHTML =
                '<div class="item"><div><div>' + syncBadge + '</div>' +
                '<div class="meta">' + lastSync + errLine + '</div></div></div>';
              document.getElementById('sync-now-btn').style.display = u.self_import_enabled ? '' : 'none';
              document.getElementById('sync-disable-btn').style.display = u.self_import_enabled ? '' : 'none';
            } else {
              syncPanel.style.display = 'none';
            }

            var notes = d.notes || [];
            document.getElementById('notes-list').innerHTML = notes.length
              ? notes.map(function (n) {
                  return '<div class="item"><div><div>' + esc(n.content) + '</div><div class="meta">' + esc(n.published_at) + '</div></div></div>';
                }).join('')
              : '<div class="empty">No notes published yet.</div>';

            var following = d.following || [];
            document.getElementById('follows-list').innerHTML = following.length
              ? following.map(function (f) {
                  return '<div class="item"><div><div class="code">' + esc(f.actor) + '</div><div class="meta">' + esc(f.state) + '</div></div>' +
                    '<button type="button" class="bad sm unfollow-btn" data-actor="' + esc(f.actor) + '">Unfollow</button></div>';
                }).join('')
              : '<div class="empty">Not following anyone from this node yet.</div>';

            loadHistory();
            loadApproved();
          });
      }
      function loadApproved() {
        fetch('/v1/me/approved', { headers: { accept: 'application/json' } })
          .then(function (r) { return r.json(); })
          .then(function (d) {
            var items = (d && d.items) || [];
            document.getElementById('approved-list').innerHTML = items.length
              ? items.map(function (it) {
                  return '<div class="item" data-actor="' + esc(it.actor) + '">' +
                    '<div style="min-width:0;flex:1">' +
                    '<a class="code" href="/?actor=' + encodeURIComponent(it.actor) + '" title="' + esc(it.actor) + '">' +
                    esc(it.handle || it.actor) + '</a>' +
                    '<div class="meta">' + esc(it.approvedAt || '') + '</div>' +
                    '<input type="text" class="note-input mono" data-note-for="' + esc(it.actor) + '"' +
                    ' value="' + esc(it.note || '') + '" placeholder="Add a note — why did you approve them?"' +
                    ' maxlength="2000" aria-label="Note for ' + esc(it.handle || it.actor) + '">' +
                    '</div>' +
                    '<div class="actions">' +
                    '<button type="button" class="sec sm save-note-btn" data-actor="' + esc(it.actor) + '">Save note</button>' +
                    '<button type="button" class="sec sm unapprove-btn" data-actor="' + esc(it.actor) + '">Remove</button>' +
                    '</div></div>';
                }).join('')
              : '<div class="empty">No approved suggestions yet. Use + next to an actor on the graph page, or add one above.</div>';
          });
      }
      document.getElementById('approved-list').addEventListener('click', function (e) {
        var un = e.target.closest('.unapprove-btn');
        if (un) {
          fetch('/v1/me/approved', {
            method: 'DELETE',
            headers: { 'content-type': 'application/json', 'x-csrf-token': csrf },
            body: JSON.stringify({ actor: un.getAttribute('data-actor') })
          }).then(function () { loadApproved(); });
          return;
        }
        var save = e.target.closest('.save-note-btn');
        if (!save) return;
        var actor = save.getAttribute('data-actor');
        var input = findNoteInput(actor);
        if (!input) return;
        fetch('/v1/me/approved/note', {
          method: 'PATCH',
          headers: { 'content-type': 'application/json', 'x-csrf-token': csrf },
          body: JSON.stringify({ actor: actor, note: input.value })
        })
          .then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
          .then(function (r) {
            if (r.s === 200) {
              show('approved-status', 'ok', 'Note saved.');
              loadApproved();
            } else {
              show('approved-status', 'err', (r.b && r.b.message) || 'Could not save the note.');
            }
          })
          .catch(function () { show('approved-status', 'err', 'Could not reach the server.'); });
      });
      // Enter inside a note field saves it, so a list of notes can be filled in
      // without reaching for the mouse.
      document.getElementById('approved-list').addEventListener('keydown', function (e) {
        if (e.key !== 'Enter') return;
        var input = e.target.closest('.note-input');
        if (!input) return;
        e.preventDefault();
        var row = input.closest('.item');
        var btn = row && row.querySelector('.save-note-btn');
        if (btn) { btn.click(); }
      });
      document.getElementById('approved-add-form').addEventListener('submit', function (e) {
        e.preventDefault();
        var actorInput = document.getElementById('approved-add-actor');
        var noteInput = document.getElementById('approved-add-note');
        var actor = actorInput.value.trim();
        if (!actor) { show('approved-status', 'err', 'Enter an actor id or handle.'); return; }
        fetch('/v1/me/approved', {
          method: 'POST',
          headers: { 'content-type': 'application/json', 'x-csrf-token': csrf },
          body: JSON.stringify({ actor: actor })
        })
          .then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
          .then(function (r) {
            if (r.s !== 201) {
              show('approved-status', 'err', (r.b && r.b.message) || 'Could not add that actor.');
              return;
            }
            var note = noteInput.value.trim();
            if (!note) {
              actorInput.value = '';
              show('approved-status', 'ok', 'Added to your approved suggestions.');
              loadApproved();
              return;
            }
            return fetch('/v1/me/approved/note', {
              method: 'PATCH',
              headers: { 'content-type': 'application/json', 'x-csrf-token': csrf },
              body: JSON.stringify({ actor: actor, note: note })
            }).then(function () {
              actorInput.value = '';
              noteInput.value = '';
              show('approved-status', 'ok', 'Added with note.');
              loadApproved();
            });
          })
          .catch(function () { show('approved-status', 'err', 'Could not reach the server.'); });
      });
      document.getElementById('approved-export').addEventListener('click', function () {
        fetch('/v1/me/approved', { headers: { accept: 'application/json' } })
          .then(function (r) { return r.json(); })
          .then(function (d) {
            var blob = new Blob([JSON.stringify(d, null, 2)], { type: 'application/json' });
            var url = URL.createObjectURL(blob);
            var a = document.createElement('a');
            a.href = url;
            a.download = 'amic-approved-suggestions.json';
            document.body.appendChild(a);
            a.click();
            document.body.removeChild(a);
            setTimeout(function () { URL.revokeObjectURL(url); }, 0);
          })
          .catch(function () { show('approved-status', 'err', 'Could not export the approved list.'); });
      });
      // The note field is looked up by an actor id that contains `/` and `:`,
      // so the selector has to be quoted rather than escaped by hand.
      function findNoteInput(actor) {
        var inputs = document.querySelectorAll('.note-input');
        for (var i = 0; i < inputs.length; i++) {
          if (inputs[i].getAttribute('data-note-for') === actor) { return inputs[i]; }
        }
        return null;
      }
      function loadHistory() {
        fetch('/v1/me/history?limit=50', { headers: { accept: 'application/json' } })
          .then(function (r) { return r.json(); })
          .then(function (d) {
            var items = d.items || [];
            document.getElementById('history-list').innerHTML = items.length
              ? items.map(function (h) {
                  var href = '/?actor=' + encodeURIComponent(h.query);
                  var label = h.label || h.query;
                  return '<div class="item"><div style="min-width:0;flex:1"><span class="badge">' + esc(h.kind) + '</span> ' +
                    '<a class="code" href="' + href + '" title="' + esc(h.query) + '">' + esc(label) + '</a>' +
                    '<div class="meta">' + esc(h.inserted_at) + '</div></div>' +
                    '<button type="button" class="sec sm del-hist" data-id="' + h.id + '">Remove</button></div>';
                }).join('')
              : '<div class="empty">No saved history yet. Request a graph on the home page to record it here.</div>';
          });
      }
      document.getElementById('profile-form').addEventListener('submit', function (e) {
        e.preventDefault();
        fetch('/v1/me', {
          method: 'PATCH',
          headers: { 'content-type': 'application/json', 'x-csrf-token': csrf },
          body: JSON.stringify({
            display_name: document.getElementById('p-name').value.trim(),
            bio: document.getElementById('p-bio').value.trim()
          })
        }).then(function (r) { return r.json(); }).then(function () {
          show('profile-status', 'ok', 'Profile updated.');
          loadAll();
        });
      });
      document.getElementById('note-form').addEventListener('submit', function (e) {
        e.preventDefault();
        fetch('/v1/me/notes', {
          method: 'POST',
          headers: { 'content-type': 'application/json', 'x-csrf-token': csrf },
          body: JSON.stringify({ content: document.getElementById('note-content').value.trim() })
        }).then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
          .then(function (r) {
            if (r.s === 201) {
              document.getElementById('note-content').value = '';
              show('note-status', 'ok', 'Note published to your ActivityPub outbox.');
              loadAll();
            } else {
              show('note-status', 'err', (r.b && r.b.message) || 'Could not publish note.');
            }
          });
      });
      document.getElementById('follow-form').addEventListener('submit', function (e) {
        e.preventDefault();
        fetch('/v1/me/follow', {
          method: 'POST',
          headers: { 'content-type': 'application/json', 'x-csrf-token': csrf },
          body: JSON.stringify({ actor: document.getElementById('follow-actor').value.trim() })
        }).then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
          .then(function (r) {
            if (r.s === 202) {
              document.getElementById('follow-actor').value = '';
              show('follow-status', 'ok', 'Follow request queued for ' + r.b.actor);
              loadAll();
            } else {
              show('follow-status', 'err', (r.b && r.b.message) || 'Could not follow actor.');
            }
          });
      });
      document.getElementById('follows-list').addEventListener('click', function (e) {
        var btn = e.target.closest('.unfollow-btn');
        if (!btn) return;
        fetch('/v1/me/follow', {
          method: 'DELETE',
          headers: { 'content-type': 'application/json', 'x-csrf-token': csrf },
          body: JSON.stringify({ actor: btn.getAttribute('data-actor') })
        }).then(function () { loadAll(); });
      });
      document.getElementById('history-list').addEventListener('click', function (e) {
        var btn = e.target.closest('.del-hist');
        if (!btn) return;
        fetch('/v1/me/history/' + btn.getAttribute('data-id'), {
          method: 'DELETE',
          headers: { 'x-csrf-token': csrf }
        }).then(function () { loadHistory(); });
      });
      document.getElementById('clear-history').addEventListener('click', function () {
        fetch('/v1/me/history', { method: 'DELETE', headers: { 'x-csrf-token': csrf } })
          .then(function () { loadHistory(); });
      });
      document.getElementById('sync-now-btn').addEventListener('click', function () {
        var btn = document.getElementById('sync-now-btn');
        btn.disabled = true;
        btn.textContent = 'Syncing…';
        fetch('/v1/me/sync', { method: 'POST', headers: { 'x-csrf-token': csrf } })
          .then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
          .then(function (r) {
            if (r.s === 200) {
              show('sync-status', 'ok', 'Synced your latest follows and public posts.');
            } else {
              show('sync-status', 'err', (r.b && r.b.message) || 'Sync failed.');
            }
            loadAll();
          })
          .then(function () { btn.disabled = false; btn.textContent = 'Sync now'; });
      });
      document.getElementById('sync-disable-btn').addEventListener('click', function () {
        fetch('/v1/me/sync', { method: 'DELETE', headers: { 'x-csrf-token': csrf } })
          .then(function () {
            show('sync-status', 'warn', 'Live daily sync disabled and token deleted.');
            loadAll();
          });
      });
      window.AmicAuth.ready.then(loadAll);
    })();
    """

    shell("Account", :account, body, js, "",
      path: "/account",
      description:
        "Your Amic Fediverse identity, graph history, bookmarks, and federation settings."
    )
  end

  @spec admin_html() :: String.t()
  def admin_html do
    body = """
    <div id="admin-gate" class="panel" style="display:none">
      <h2>Admin access required</h2>
      <p id="admin-gate-msg" class="hint">Sign in with an instance admin account to approve registrations and manage invite codes.</p>
      <p><a href="/login">Go to Sign in</a></p>
    </div>

    <div id="admin-app" style="display:none">
      <section class="panel">
        <h2>Pending Approvals</h2>
        <div id="pending-list"></div>
      </section>

      <section class="panel">
        <h2>Invite Codes</h2>
        <form id="invite-form" style="display:flex;gap:10px;flex-wrap:wrap;align-items:flex-end;margin-bottom:14px">
          <div style="flex:1;min-width:180px">
            <label for="inv-note">Note (optional)</label>
            <input id="inv-note" type="text" placeholder="e.g. For Alice">
          </div>
          <div style="width:110px">
            <label for="inv-max">Max uses</label>
            <input id="inv-max" type="number" min="1" max="1000" value="1">
          </div>
          <button type="submit" class="sm">Create invite</button>
        </form>
        <div id="invite-status" class="status"></div>
        <div id="invites-list" style="margin-top:12px"></div>
      </section>

      <section class="panel">
        <h2>Feed Crawl Seeds</h2>
        <form id="seeds-form">
          <div class="field">
            <label for="seeds-input">Fediverse accounts to crawl (one per line or comma-separated)</label>
            <textarea id="seeds-input" class="mono" placeholder="@alice@mastodon.social&#10;https://fosstodon.org/@kev&#10;https://lemmy.world/u/bob"></textarea>
            <p class="hint">Accepts handles, profile URLs, or ActivityPub IDs. Blank lines and <code>#</code> comments are ignored; SSRF, opt-out, and per-host daily budgets are enforced automatically.</p>
          </div>
          <div style="display:flex;gap:10px;flex-wrap:wrap;align-items:flex-end">
            <div style="width:110px">
              <label for="seeds-depth">Depth</label>
              <input id="seeds-depth" type="number" min="1" max="3" value="2">
            </div>
            <div style="width:130px">
              <label for="seeds-max">Max actors</label>
              <input id="seeds-max" type="number" min="1" max="500" value="100">
            </div>
            <button id="seeds-btn" type="submit" class="sm">Queue crawl seeds</button>
          </div>
          <div id="seeds-status" class="status"></div>
        </form>
      </section>

      <section class="panel">
        <h2>All Registered Users</h2>
        <div id="users-list"></div>
      </section>
    </div>
    """

    js = """
    (function () {
      var csrf = '';
      function showInviteStatus(kind, msg) {
        var el = document.getElementById('invite-status');
        el.className = 'status show ' + kind;
        el.textContent = msg;
      }
      function loadAdmin() {
        fetch('/v1/admin/overview', { headers: { accept: 'application/json' } })
          .then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
          .then(function (r) {
            if (r.s !== 200) {
              document.getElementById('admin-gate').style.display = '';
              document.getElementById('admin-app').style.display = 'none';
              if (r.b && r.b.message) { document.getElementById('admin-gate-msg').textContent = r.b.message; }
              return;
            }
            csrf = r.b.csrf_token || '';
            document.getElementById('admin-gate').style.display = 'none';
            document.getElementById('admin-app').style.display = '';

            var pending = r.b.pending_users || [];
            document.getElementById('pending-list').innerHTML = pending.length
              ? pending.map(function (u) {
                  return '<div class="item"><div><div class="code">' + esc(u.handle) + '</div>' +
                    '<div class="meta">' + esc(u.registration_note || 'No registration note') + ' · ' + esc(u.inserted_at) + '</div></div>' +
                    '<div class="actions">' +
                    '<button type="button" class="good sm user-act" data-action="approve" data-id="' + u.id + '">Approve</button>' +
                    '<button type="button" class="bad sm user-act" data-action="reject" data-id="' + u.id + '">Reject</button>' +
                    '</div></div>';
                }).join('')
              : '<div class="empty">No pending registrations.</div>';

            var invites = r.b.invites || [];
            document.getElementById('invites-list').innerHTML = invites.length
              ? invites.map(function (inv) {
                  var badge = inv.active ? '<span class="badge active">active</span>' : '<span class="badge rejected">inactive</span>';
                  var revokeBtn = inv.active ? '<button type="button" class="bad sm revoke-inv" data-id="' + inv.id + '">Revoke</button>' : '';
                  return '<div class="item"><div><div class="code">' + esc(inv.code) + ' ' + badge + '</div>' +
                    '<div class="meta">Used ' + inv.uses_count + '/' + inv.max_uses + (inv.note ? ' · ' + esc(inv.note) : '') + '</div></div>' +
                    '<div class="actions">' + revokeBtn + '</div></div>';
                }).join('')
              : '<div class="empty">No invite codes created yet.</div>';

            var users = r.b.users || [];
            document.getElementById('users-list').innerHTML = users.length
              ? users.map(function (u) {
                  var act = (u.status === 'active' && u.role !== 'admin')
                    ? '<button type="button" class="bad sm user-act" data-action="suspend" data-id="' + u.id + '">Suspend</button>'
                    : (u.status !== 'active' ? '<button type="button" class="good sm user-act" data-action="approve" data-id="' + u.id + '">Activate</button>' : '');
                  return '<div class="item"><div><div class="code">' + esc(u.handle) + ' <span class="badge ' + esc(u.status) + '">' + esc(u.status) + '</span>' +
                    (u.role === 'admin' ? ' <span class="badge">admin</span>' : '') + '</div>' +
                    '<div class="meta">Joined ' + esc(u.inserted_at) + '</div></div>' +
                    '<div class="actions">' + act + '</div></div>';
                }).join('')
              : '<div class="empty">No registered users.</div>';
          });
      }
      document.getElementById('invite-form').addEventListener('submit', function (e) {
        e.preventDefault();
        fetch('/v1/admin/invites', {
          method: 'POST',
          headers: { 'content-type': 'application/json', 'x-csrf-token': csrf },
          body: JSON.stringify({
            note: document.getElementById('inv-note').value.trim(),
            max_uses: parseInt(document.getElementById('inv-max').value, 10) || 1
          })
        }).then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
          .then(function (r) {
            if (r.s === 201) {
              document.getElementById('inv-note').value = '';
              showInviteStatus('ok', 'Created invite code: ' + r.b.invite.code);
              loadAdmin();
            } else {
              showInviteStatus('err', (r.b && r.b.message) || 'Could not create invite.');
            }
          });
      });
      document.getElementById('admin-app').addEventListener('click', function (e) {
        var actBtn = e.target.closest('.user-act');
        if (actBtn) {
          fetch('/v1/admin/users/' + actBtn.getAttribute('data-id') + '/' + actBtn.getAttribute('data-action'), {
            method: 'POST',
            headers: { 'x-csrf-token': csrf }
          }).then(function () { loadAdmin(); });
          return;
        }
        var revBtn = e.target.closest('.revoke-inv');
        if (revBtn) {
          fetch('/v1/admin/invites/' + revBtn.getAttribute('data-id'), {
            method: 'DELETE',
            headers: { 'x-csrf-token': csrf }
          }).then(function () { loadAdmin(); });
        }
      });
      document.getElementById('seeds-form').addEventListener('submit', function (e) {
        e.preventDefault();
        var btn = document.getElementById('seeds-btn');
        var st = document.getElementById('seeds-status');
        var raw = document.getElementById('seeds-input').value;
        btn.disabled = true;
        btn.textContent = 'Queueing…';
        fetch('/v1/admin/crawl/seeds', {
          method: 'POST',
          headers: { 'content-type': 'application/json', 'x-csrf-token': csrf },
          body: JSON.stringify({
            seeds: raw,
            max_depth: parseInt(document.getElementById('seeds-depth').value, 10) || 2,
            max_actors: parseInt(document.getElementById('seeds-max').value, 10) || 100
          })
        }).then(function (r) { return r.json().then(function (b) { return { s: r.status, b: b }; }); })
          .then(function (r) {
            if (r.s === 202) {
              st.className = 'status show ok';
              st.textContent = 'Queued ' + r.b.queued_count + ' seed(s)' +
                (r.b.skipped_count ? ' (' + r.b.skipped_count + ' skipped).' : '.');
              if (r.b.queued_count > 0) { document.getElementById('seeds-input').value = ''; }
            } else {
              st.className = 'status show err';
              st.textContent = (r.b && r.b.message) || 'Could not queue seeds.';
            }
          })
          .catch(function () {
            st.className = 'status show err';
            st.textContent = 'Could not reach the server.';
          })
          .then(function () {
            btn.disabled = false;
            btn.textContent = 'Queue crawl seeds';
          });
      });
      window.AmicAuth.ready.then(loadAdmin);
    })();
    """

    shell("Admin", :admin, body, js, "",
      path: "/admin",
      description: "Amic instance administration: registrations, invite codes, and crawl seeds."
    )
  end

  @spec profile_html(AmicStore.LocalUser.t(), keyword()) :: String.t()
  def profile_html(user, opts) do
    handle = Keyword.fetch!(opts, :handle)
    actor_id = Keyword.fetch!(opts, :actor_id)
    followers = Keyword.get(opts, :followers, 0)
    following = Keyword.get(opts, :following, 0)
    notes = Keyword.get(opts, :notes, [])

    notes_html =
      if notes == [] do
        ~S(<div class="empty">No public notes yet.</div>)
      else
        Enum.map_join(notes, "", fn n ->
          """
          <div class="item">
            <div>
              <div>#{escape_html(n.content)}</div>
              <div class="meta">#{escape_html(DateTime.to_iso8601(n.published_at))}</div>
            </div>
          </div>
          """
        end)
      end

    body = """
    <section class="panel">
      <h2>Fediverse Profile</h2>
      <div class="item">
        <div>
          <div style="font-size:17px;font-weight:600">#{escape_html(user.display_name || user.username)}</div>
          <div class="code" style="color:var(--muted)">#{escape_html(handle)}</div>
          #{if user.bio && user.bio != "", do: "<p style=\"margin:10px 0 0\">#{escape_html(user.bio)}</p>", else: ""}
          <div class="meta" style="margin-top:8px">#{followers} followers · #{following} following · ActivityPub ID: <code>#{escape_html(actor_id)}</code></div>
        </div>
      </div>
    </section>
    <section class="panel">
      <h2>Public Notes</h2>
      #{notes_html}
    </section>
    """

    shell(handle, :none, body, "", "",
      path: "/users/#{user.username}",
      description: profile_description(user, handle, followers, following)
    )
  end

  defp nav_class(active, active), do: "active"
  defp nav_class(_active, _target), do: ""

  # A profile's own bio is the most useful description a card can carry, so it
  # wins when present. Without one, fall back to the counts, which at least say
  # something true about the account rather than repeating the site tagline.
  defp profile_description(user, handle, followers, following) do
    case user.bio do
      <<_::utf8, _::binary>> = bio ->
        bio

      _ ->
        "#{handle} on Amic — #{followers} followers, #{following} following."
    end
  end

  defp escape_html(str) do
    str
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end
end
