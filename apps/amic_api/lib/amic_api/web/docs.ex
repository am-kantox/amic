defmodule AmicApi.Web.Docs do
  @moduledoc """
  Self-contained server-rendered documentation pages for Amic.

  Covers five focused guides under `/docs`:

    * `/docs` — What is Amic, how ranking works, and privacy/politeness overview
    * `/docs/gui` — Using the web GUI, interactive graph, Fediverse OAuth, local accounts, and `/admin`
    * `/docs/http-api` — Plain HTTP API reference with curl examples and status codes
    * `/docs/activitypub` — FEP-7e9f & ActivityPub inbox delivery, JSON-LD payloads, and HTTP Signatures
    * `/docs/fediverse-guide` — Guidance for Fediverse users (opt-out, privacy) and instance admins (politeness, budgets, robots.txt)

  Follows the same zero-dependency, dark developer-tooling aesthetic as
  `AmicApi.Web.Page` and `AmicApi.Web.Pages`. Every endpoint URL and WebFinger
  handle is derived dynamically from the configured public origin so examples
  work copy-paste against the running node.
  """

  alias AmicActivitypub.Client
  alias AmicApi.Router
  alias AmicApi.Web.Meta

  @pages [
    %{
      slug: :overview,
      path: "/docs",
      label: "Overview",
      short: "What is Amic",
      description:
        "What Amic is, how federated subscription suggestions work, and the privacy and politeness principles behind it."
    },
    %{
      slug: :gui,
      path: "/docs/gui",
      label: "Web GUI",
      short: "Using the GUI",
      description:
        "How to explore neighbourhood graphs, interpret suggestions, sign in with your Fediverse account, and manage an Amic node."
    },
    %{
      slug: :http_api,
      path: "/docs/http-api",
      label: "HTTP API",
      short: "HTTP API reference",
      description:
        "Complete HTTP API reference for Amic: suggestions, graphs, bridges, reciprocity, why-not explanations, opt-out, crawling, and budgets."
    },
    %{
      slug: :activitypub,
      path: "/docs/activitypub",
      label: "FEP-7e9f & ActivityPub",
      short: "FEP-7e9f & ActivityPub",
      description:
        "How to integrate with Amic over ActivityPub using FEP-7e9f: aggregator discovery, inbox delivery, JSON-LD objects, and HTTP Signatures."
    },
    %{
      slug: :fediverse_guide,
      path: "/docs/fediverse-guide",
      label: "Users & Admins",
      short: "For Fediverse users & admins",
      description:
        "Opt-out controls, discoverability, crawler User-Agent, robots.txt, daily host budgets, and Authorised Fetch for Fediverse users and instance admins."
    }
  ]

  @doc """
  Render the documentation overview page (`/docs`).
  """
  @spec overview_html() :: String.t()
  def overview_html do
    origin = Meta.public_origin()
    actor_id = Router.aggregator_id()
    host = origin_host(origin)

    body = """
    <div class="doc-hero">
      <div class="eyebrow">Documentation</div>
      <h1>What is Amic?</h1>
      <p class="lead">
        <em>Amic</em> is Catalan for &ldquo;friend&rdquo;. In the Fediverse, friendship is subscription.
        Amic builds a graph of public ActivityPub subscriptions, languages, and subject matter to answer:
        <strong>&ldquo;Who should this person subscribe to next, and why?&rdquo;</strong>
      </p>
    </div>

    <div class="card-grid">
      <a class="doc-card" href="/docs/gui">
        <div class="card-kicker">Interactive</div>
        <h3>Using the Web GUI</h3>
        <p>Explore neighbourhood graphs, hover actor cards, sign in with your Fediverse account, and sync your follows.</p>
      </a>
      <a class="doc-card" href="/docs/http-api">
        <div class="card-kicker">REST / JSON</div>
        <h3>HTTP API Reference</h3>
        <p>Query suggestions, graphs, echo-chamber bridges, reciprocity, why-not explanations, and crawl budgets with plain HTTP.</p>
      </a>
      <a class="doc-card" href="/swagger">
        <div class="card-kicker">OpenAPI 3.0.3</div>
        <h3>Interactive Swagger UI</h3>
        <p>Browse every HTTP endpoint, inspect JSON schemas, copy curl commands, try requests live, or download <code>/openapi.json</code>.</p>
      </a>
      <a class="doc-card" href="/docs/activitypub">
        <div class="card-kicker">Protocol</div>
        <h3>FEP-7e9f &amp; ActivityPub</h3>
        <p>Discover the <code>amic:Aggregator</code> actor, send signed <code>Create</code> activities to the inbox, and handle opt-outs.</p>
      </a>
      <a class="doc-card" href="/docs/fediverse-guide">
        <div class="card-kicker">Operations &amp; Privacy</div>
        <h3>Users &amp; Instance Admins</h3>
        <p>How to opt out, control discoverability, audit our daily crawl budget on your host, and configure <code>robots.txt</code>.</p>
      </a>
    </div>

    <h2 id="why-amic">Why Amic exists</h2>
    <p>
      Existing recommendation surfaces in the Fediverse are instance-local. Someone on a small instance
      only sees suggestions drawn from a tiny local corpus, while someone on a large instance is pushed
      toward already-popular accounts. Neither reflects the wider network.
    </p>
    <p>
      At the same time, asking every Fediverse client to build its own crawler multiplies load on instances
      that never asked for it. Amic is a shared, polite, standards-based aggregator implementing
      <strong>FEP-7e9f (Federated subscription suggestions)</strong> so clients, instances, and individuals
      can query one respectful index instead of crawling independently.
    </p>

    <h2 id="how-it-works">How suggestions are generated</h2>
    <ol class="steps">
      <li>
        <strong>Polite public graph ingest:</strong> Amic crawls publicly addressable ActivityPub actor
        documents and following/followers collections (depth-2 neighbourhoods) while honouring
        <code>robots.txt</code>, per-host rate limits, and daily host budgets.
      </li>
      <li>
        <strong>Semantic profiling without storing post bodies:</strong> Public posts are analysed for
        language (BCP 47 tags) and subject matter (LSA topic vectors) to build actor topic profiles.
        Raw post text is <em>never</em> stored — only derived language tags, topic weights, and hashes.
      </li>
      <li>
        <strong>Graph-walk ranking:</strong> A Personalized PageRank / random-walk engine scores candidate
        accounts in the person of interest&rsquo;s neighbourhood using shared subscriptions, mutual
        connections, and optional language/subject filters.
      </li>
      <li>
        <strong>Filtering &amp; diversity:</strong> Candidates who are already followed, marked
        <code>discoverable: false</code>, or opted out via <code>amic:OptOut</code> are excluded. Results
        are capped at most <strong>3 suggestions per instance</strong> so a single large server cannot
        dominate the list.
      </li>
      <li>
        <strong>Human-readable reasons:</strong> Every suggestion ships with a relative
        <code>confidence</code> score (<code>0.0..1.0</code>) and plain-language <code>reason</code>
        strings explaining why the account was suggested (for example, shared subscriptions or overlapping
        topics).
      </li>
    </ol>

    <h2 id="modes">Four ways to explore</h2>
    <div class="table-wrap">
      <table>
        <thead>
          <tr><th>Mode</th><th>Endpoint / Surface</th><th>What it answers</th></tr>
        </thead>
        <tbody>
          <tr>
            <td><strong>Standard suggestions</strong></td>
            <td><code>POST /v1/suggestions</code> &amp; <code>/actor/inbox</code></td>
            <td>Accounts most aligned with your subscriptions, languages, and subjects.</td>
          </tr>
          <tr>
            <td><strong>Neighbourhood graph</strong></td>
            <td><a href="/">Web GUI</a> &amp; <code>GET /v1/graph/:ap_id</code></td>
            <td>Interactive force-directed graph of your 2-hop neighbourhood plus ranked suggestions.</td>
          </tr>
          <tr>
            <td><strong>Echo-chamber bridges</strong></td>
            <td><code>POST /v1/bridges</code></td>
            <td>High-betweenness accounts that connect your neighbourhood to adjacent communities.</td>
          </tr>
          <tr>
            <td><strong>Reciprocity</strong></td>
            <td><code>POST /v1/reciprocal</code></td>
            <td>Accounts that already follow you which you do not follow back yet.</td>
          </tr>
        </tbody>
      </table>
    </div>

    <h2 id="node-identity">This node&rsquo;s identity</h2>
    <div class="table-wrap">
      <table>
        <tbody>
          <tr><th>Web origin</th><td><code>#{escape_html(origin)}</code></td></tr>
          <tr><th>Aggregator Actor ID</th><td><code>#{escape_html(actor_id)}</code></td></tr>
          <tr><th>WebFinger handle</th><td><code>acct:amic@#{escape_html(host)}</code></td></tr>
          <tr><th>ActivityPub Inbox</th><td><code>#{escape_html(actor_id)}/inbox</code></td></tr>
          <tr><th>HTTP Query Endpoint</th><td><code>#{escape_html(origin)}/v1/suggestions</code></td></tr>
          <tr><th>FEP Namespace</th><td><code>https://w3id.org/fep/7e9f#</code> (revision 1)</td></tr>
        </tbody>
      </table>
    </div>

    <div class="callout good">
      <strong>Privacy &amp; politeness by design.</strong>
      Amic only reads publicly addressable ActivityPub data, never stores post bodies, respects
      <code>discoverable: false</code>, honours instant <code>amic:OptOut</code> requests, follows
      <code>robots.txt</code>, and enforces strict per-host rate limits and daily crawl budgets.
      See <a href="/docs/fediverse-guide">For Fediverse Users &amp; Instance Admins</a> for details.
    </div>
    """

    render(:overview, body)
  end

  @doc """
  Render the Web GUI documentation page (`/docs/gui`).
  """
  @spec gui_html() :: String.t()
  def gui_html do
    body = """
    <div class="doc-hero">
      <div class="eyebrow">Web Interface</div>
      <h1>Using the Web GUI</h1>
      <p class="lead">
        Amic&rsquo;s web interface lets you inspect any discoverable Fediverse actor&rsquo;s
        neighbourhood graph, browse ranked subscription suggestions, and manage your own
        Fediverse identity or sync settings without writing a line of code.
      </p>
    </div>

    <h2 id="requesting-a-graph">1. Requesting a neighbourhood graph</h2>
    <p>Open the <a href="/">Graph home page</a> and fill in the left-hand form:</p>
    <ul>
      <li>
        <strong>Person of interest:</strong> Enter an ActivityPub actor ID
        (<code>https://fosstodon.org/users/kev</code>), a profile URL
        (<code>https://fosstodon.org/@kev</code>), or a Fediverse handle
        (<code>@kev@fosstodon.org</code>). As you type, Amic searches its index via
        <code>GET /v1/search</code> and offers matching actors in a dropdown.
      </li>
      <li>
        <strong>Suggestions (1&ndash;100):</strong> How many ranked suggestions to return (default <code>10</code>).
      </li>
      <li>
        <strong>Languages (optional):</strong> Comma-separated BCP 47 language tags such as
        <code>ca, en</code> or <code>es, fr</code>. Leave blank for no language filter.
      </li>
    </ul>

    <div class="callout info">
      <strong>Hourly rate limit &amp; auto-crawling:</strong>
      Graphs are cached and limited to <strong>once per hour per actor</strong>. If you request an actor
      again inside the window, Amic returns the cached payload or tells you exactly how long to wait
      (<code>429</code>). If the actor is not in the index yet, Amic queues a polite background crawl
      (<code>202</code>) so you can check back after it completes.
    </div>

    <h2 id="reading-results">2. Reading the results</h2>
    <p>Once loaded, the right-hand panel shows four sections, in this order:</p>
    <ul>
      <li>
        <strong>Summary stats &amp; Queue fresh crawl:</strong> Displays the number of actors, edges, and
        suggestions in the neighbourhood. Click <strong>Queue fresh crawl</strong> to enqueue a polite
        re-crawl (deduplicated for 5 minutes and subject to host budgets).
      </li>
      <li>
        <strong>Interactive SVG graph:</strong> A force-directed layout of up to 120 actors in the
        neighbourhood:
        <ul>
          <li><span class="dot seed"></span> <strong>Blue (Seed)</strong> &mdash; the person of interest.</li>
          <li><span class="dot followed"></span> <strong>Orange (Followed)</strong> &mdash; accounts the seed already follows.</li>
          <li><span class="dot good"></span> <strong>Green (Suggested)</strong> &mdash; recommended accounts.</li>
          <li><span class="dot node"></span> <strong>Grey (Neighbour)</strong> &mdash; other 2-hop actors in the neighbourhood.</li>
        </ul>
        Scroll to zoom, drag to pan, double-click (or click <strong>Reset</strong>) to re-fit the view,
        and click any node to open their profile in a new tab.
      </li>
      <li>
        <strong>Top suggestions:</strong> Each card links to the suggested actor, shows its relative
        confidence score and visual bar, describes the author's content in a one-line summary (the
        same text the hover card shows), and lists human-readable reasons (such as shared
        subscriptions or topic overlap).
      </li>
      <li>
        <strong>Hover actor cards &amp; quality clusters:</strong> Hover or keyboard-focus any graph node
        or pill under <em>Actors in the neighbourhood</em> (grouped into <strong>Top 10%</strong>,
        <strong>Next 20%</strong>, and <strong>Others</strong>) to see a tooltip card with their handle,
        topic inclination, top tags, languages, and quality score.
      </li>
    </ul>

    <h3 id="approved-suggestions">Approved suggestions</h3>
    <p>
      Signed-in users get a <strong>+</strong> button next to each actor under
      <em>Actors in the neighbourhood</em>. Pressing it adds that actor to your
      <strong>approved suggestions</strong> &mdash; a local list, kept on your account, of the
      suggestions you have accepted. Press <strong>&minus;</strong> to take one off again.
    </p>
    <p>
      Approving is a curation decision, not a federation act: nothing is sent to the approved
      actor's server and no follow is created. The list exists so you can keep your picks and
      carry them elsewhere &mdash; <strong>Export</strong> downloads it as JSON
      (<code>amic-approved-suggestions/1</code>) to load on another Amic server.
    </p>
    <p>
      On <a href="/account">/account</a> you can edit the list by hand: add an actor by id or
      handle, remove one, and attach a <strong>note</strong> to any entry &mdash; your own
      reminder of why you approved them. Notes are never published and never federated, and they
      travel with the export. Importing a document merges it into your list rather than replacing
      it, so an import never removes an approval you made on this server.
    </p>
    <h2 id="sign-in-fediverse">3. Sign in with your Fediverse account</h2>
    <p>
      You do not need to create a separate password to use Amic. From the home page or
      <a href="/login">Sign in</a>, enter your instance domain or handle (for example
      <code>mastodon.social</code> or <code>@you@mastodon.social</code>).
    </p>
    <p>
      Amic works with Mastodon, Pleroma, Akkoma, GoToSocial, Pixelfed, and other Mastodon-compatible
      OAuth instances. Signing in with your Fediverse account:
    </p>
    <ul>
      <li>
        <strong>Unlocks your own private/non-discoverable graph:</strong> Even if your profile is set to
        <code>discoverable: false</code>, signing in proves you own the account so Amic can show
        <em>you</em> your own graph and suggestions while still hiding it from everyone else.
      </li>
      <li>
        <strong>Enables live daily self-import:</strong> Amic requests read-only OAuth access to verify
        your identity and sync your follows and latest 100 public posts daily for richer suggestions.
        Your token is stored encrypted at rest, and you can trigger a manual sync or click
        <strong>Disable &amp; delete token</strong> at any time on <a href="/account">/account</a>.
      </li>
      <li>
        <strong>Saves graph history:</strong> Your recent graph queries appear in the left sidebar and on
        <a href="/account">/account</a> for one-click replay.
      </li>
    </ul>

    <h2 id="local-accounts">4. Local Amic accounts &amp; federation</h2>
    <p>
      You can also <a href="/register">register a local account</a> directly on this node to obtain a
      Fediverse handle (<code>@username@this-host</code>):
    </p>
    <ul>
      <li>
        <strong>With an invite code:</strong> Your account is activated immediately.
      </li>
      <li>
        <strong>Without an invite code:</strong> Your registration is queued for instance admin approval
        (you can include an optional note for the admin).
      </li>
    </ul>
    <p>
      From <a href="/account">/account</a>, local users can edit their display name and bio, publish
      public ActivityPub notes to their outbox, follow or unfollow remote Fediverse actors, and manage
      their saved history and bookmarks.
    </p>

    <h2 id="admin-panel">5. Node administration (<code>/admin</code>)</h2>
    <p>
      Instance admins signed into an admin account can open <a href="/admin">/admin</a> to:
    </p>
    <ul>
      <li>Approve, reject, or suspend local account registrations.</li>
      <li>Create and revoke invite codes (with configurable max uses and notes).</li>
      <li>
        <strong>Feed crawl seeds:</strong> Paste Fediverse handles, profile URLs, or ActivityPub IDs
        (one per line or comma-separated) with configurable crawl depth (1&ndash;3) and max actors
        (1&ndash;500). SSRF checks, opt-outs, and daily host budgets are enforced automatically.
      </li>
    </ul>
    """

    render(:gui, body)
  end

  @doc """
  Render the HTTP API documentation page (`/docs/http-api`).
  """
  @spec http_api_html() :: String.t()
  def http_api_html do
    origin = Meta.public_origin()
    host = origin_host(origin)

    body = """
    <div class="doc-hero">
      <div class="eyebrow">HTTP API</div>
      <h1>HTTP API Reference</h1>
      <p class="lead">
        FEP-7e9f defines ActivityPub inbox delivery as the required transport and an optional
        <code>amic:queryEndpoint</code> over plain HTTP. Amic exposes that HTTP surface &mdash;
        plus graph, bridge, reciprocity, explanation, crawl, and budget endpoints &mdash; so web apps,
        bots, and scripts can integrate easily.
      </p>
      <p>
        For third-party clients and SDK generators, explore the interactive
        <a href="/swagger"><strong>Swagger UI (/swagger)</strong></a> or fetch the machine-readable
        <a href="/openapi.json"><strong>OpenAPI 3.0.3 spec (/openapi.json)</strong></a>.
      </p>
    </div>

    <h2 id="conventions">Conventions &amp; error format</h2>
    <ul>
      <li><strong>Base URL:</strong> <code>#{escape_html(origin)}</code></li>
      <li><strong>Content-Type:</strong> Responses return <code>application/activity+json</code> (or <code>application/jrd+json</code> for WebFinger). Send <code>Content-Type: application/json</code> or <code>application/activity+json</code> on <code>POST</code> requests.</li>
      <li><strong>Errors:</strong> Every error returns a JSON object with machine-readable <code>error</code> and human-readable <code>message</code> keys:</li>
    </ul>
    #{code_block("json", ~S({"error": "not_found", "message": "That actor is not in the index."}))}

    <div class="table-wrap">
      <table>
        <thead>
          <tr><th>Status</th><th>Meaning</th></tr>
        </thead>
        <tbody>
          <tr><td><code>200 OK</code></td><td>Request succeeded; JSON payload returned.</td></tr>
          <tr><td><code>202 Accepted</code></td><td>Crawl queued (<code>crawl_queued</code>) or opt-out accepted.</td></tr>
          <tr><td><code>400 Bad Request</code></td><td>Malformed JSON or missing required fields (e.g. <code>personOfInterest</code>).</td></tr>
          <tr><td><code>401 Unauthorized</code></td><td>Missing or invalid HTTP Signature when required (e.g. non-discoverable actor or opt-out).</td></tr>
          <tr><td><code>403 Forbidden</code></td><td>Valid signature, but not allowed (e.g. third-party query for a <code>discoverable: false</code> actor or opt-out actor mismatch).</td></tr>
          <tr><td><code>404 Not Found</code></td><td>Actor not in the index (and auto-crawl was skipped) or unknown route.</td></tr>
          <tr><td><code>422 Unprocessable Entity</code></td><td>Crawl skipped (invalid URL, opted out, or host daily budget exhausted) or unsupported activity.</td></tr>
          <tr><td><code>429 Too Many Requests</code></td><td>Hourly graph limit hit; check the <code>Retry-After</code> header (seconds).</td></tr>
          <tr><td><code>503 Service Unavailable</code></td><td>Returned by <code>GET /ready</code> if PostgreSQL is unreachable.</td></tr>
        </tbody>
      </table>
    </div>

    <h2 id="discovery">Discovery &amp; health</h2>
    <div class="endpoint">
      <div class="ep-head"><span class="method get">GET</span><code>/health</code> &amp; <code>/ready</code></div>
      <p><code>/health</code> checks HTTP liveness; <code>/ready</code> also verifies PostgreSQL connectivity.</p>
    </div>
    <div class="endpoint">
      <div class="ep-head"><span class="method get">GET</span><code>/actor</code></div>
      <p>Returns the <code>amic:Aggregator</code> ActivityPub actor document, including <code>amic:queryEndpoint</code>, <code>amic:supportedLanguages</code>, <code>amic:supportedSubjects</code>, <code>amic:vocabularyRevision</code>, and <code>publicKey</code>. FEP-844e <code>generator.implements</code> is included for signed-in sessions; rate-limited.</p>
    </div>
    <div class="endpoint">
      <div class="ep-head"><span class="method get">GET</span><code>/.well-known/nodeinfo</code> &amp; <code>/nodeinfo/2.1</code></div>
      <p>NodeInfo 2.1 (FEP-f1d5) server discovery (requires login, rate-limited): advertises software metadata, <code>activitypub</code> protocol support, usage counts, supported FEPs, and links to <code>/actor</code>, <code>/v1/suggestions</code>, <code>/openapi.json</code>, and <code>/swagger</code>.</p>
    </div>
    <div class="endpoint">
      <div class="ep-head"><span class="method get">GET</span><code>/.well-known/webfinger?resource=acct:amic@#{escape_html(host)}</code></div>
      <p>Resolves the aggregator actor (and any local node users) via WebFinger (<code>application/jrd+json</code>).</p>
    </div>
    <div class="endpoint">
      <div class="ep-head"><span class="method get">GET</span><code>/v1/search?q=alice&amp;limit=10</code></div>
      <p>Unauthenticated prefix/handle search over indexed public actors. Returns <code>{"query": "...", "actors": [...]}</code>.</p>
    </div>

    <h2 id="suggestions">POST /v1/suggestions</h2>
    <p>
      The FEP-7e9f <code>amic:queryEndpoint</code>. Accepts an <code>amic:SuggestionRequest</code> body
      and returns an <code>amic:SuggestionCollection</code> sorted by descending <code>confidence</code>.
    </p>
    <ul>
      <li><strong>Unsigned requests:</strong> Allowed when <code>personOfInterest</code> is marked <code>discoverable: true</code>.</li>
      <li><strong>Signed requests / browser session:</strong> Required when <code>personOfInterest</code> is <code>discoverable: false</code> (and the signer must be that actor).</li>
      <li><strong>Filtering rules:</strong> <strong>AND</strong> across criteria (languages &amp; subjects), <strong>OR</strong> within a criterion. Omitting or passing an empty list removes that constraint. Actors without a topic profile are not penalised by a subject filter.</li>
      <li><strong>Unknown actor:</strong> Returns <code>202 Accepted</code> with <code>"status": "crawl_queued"</code> when auto-crawl queues the actor, or <code>404</code> if skipped.</li>
    </ul>
    #{code_block("bash", """
    curl -sS -X POST #{origin}/v1/suggestions \\
      -H 'Content-Type: application/activity+json' \\
      -d '{
        "@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/fep/7e9f"],
        "type": "amic:SuggestionRequest",
        "personOfInterest": "https://fosstodon.org/users/kev",
        "languages": ["en"],
        "subjects": ["linux", "fediverse"],
        "excludeBlocked": true,
        "limit": 10
      }'
    """)}
    <p>Example <code>200 OK</code> response:</p>
    #{code_block("json", """
    {
      "@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/fep/7e9f"],
      "id": "#{origin}/suggestions/...",
      "type": "amic:SuggestionCollection",
      "attributedTo": "#{origin}/actor",
      "personOfInterest": "https://fosstodon.org/users/kev",
      "totalItems": 1,
      "orderedItems": [
        {
          "type": "amic:Suggestion",
          "suggestion": "https://hachyderm.io/users/example",
          "confidence": 0.82,
          "reason": [
            "shares 14 subscriptions with you",
            "posts about linux, fediverse"
          ]
        }
      ]
    }
    """)}

    <h2 id="graph">GET /v1/graph/:ap_id</h2>
    <p>
      Returns the 2-hop neighbourhood (<code>nodes</code>, <code>edges</code>) together with ranked
      <code>suggestions</code> in the JSON shape consumed by the web GUI. URL-encode <code>:ap_id</code>
      (handles like <code>@kev@fosstodon.org</code> are also resolved).
    </p>
    <ul>
      <li><strong>Query parameters:</strong> <code>limit</code> (1&ndash;100, default 20), <code>langs</code> (comma-separated BCP 47 codes, e.g. <code>ca,en</code>).</li>
      <li><strong>Rate limit:</strong> Once per hour per actor (cached responses are served immediately; uncached repeats return <code>429</code> with <code>Retry-After</code>).</li>
      <li><strong>Authorization:</strong> Same discoverability rules as <code>POST /v1/suggestions</code>.</li>
    </ul>
    #{code_block("bash", """
    curl -sS "#{origin}/v1/graph/https%3A%2F%2Ffosstodon.org%2Fusers%2Fkev?limit=10&langs=en"
    """)}

    <h2 id="bridges-reciprocal">POST /v1/bridges &amp; POST /v1/reciprocal</h2>
    <p>
      Both accept the same <code>amic:SuggestionRequest</code> JSON body and return an
      <code>amic:SuggestionCollection</code>:
    </p>
    <ul>
      <li>
        <strong><code>POST /v1/bridges</code>:</strong> Echo-chamber-breaking suggestions using
        betweenness centrality to surface actors who bridge distinct clusters around your neighbourhood.
      </li>
      <li>
        <strong><code>POST /v1/reciprocal</code>:</strong> Accounts that already follow
        <code>personOfInterest</code> which they do not yet follow back.
      </li>
    </ul>
    #{code_block("bash", """
    curl -sS -X POST #{origin}/v1/bridges \\
      -H 'Content-Type: application/json' \\
      -d '{"type":"amic:SuggestionRequest","personOfInterest":"https://fosstodon.org/users/kev","limit":5}'

    curl -sS -X POST #{origin}/v1/reciprocal \\
      -H 'Content-Type: application/json' \\
      -d '{"type":"amic:SuggestionRequest","personOfInterest":"https://fosstodon.org/users/kev","limit":5}'
    """)}

    <h2 id="why-not">GET /v1/why-not/:ap_id/:actor</h2>
    <p>
      Answers <em>&ldquo;Why wasn&rsquo;t Bob in Alice&rsquo;s suggestions?&rdquo;</em>. Both path
      segments should be URL-encoded ActivityPub IDs (or handles). Accepts optional
      <code>?langs=ca,en</code>.
    </p>
    #{code_block("bash", """
    curl -sS "#{origin}/v1/why-not/https%3A%2F%2Fmastodon.example%2Fusers%2Falice/https%3A%2F%2Fmastodon.example%2Fusers%2Fbob?langs=en"
    """)}
    #{code_block("json", """
    {
      "personOfInterest": "https://mastodon.example/users/alice",
      "actor": "https://mastodon.example/users/bob",
      "suggested": false,
      "reason": "already_followed",
      "message": "You already follow this actor."
    }
    """)}

    <h2 id="optout-http">POST /v1/optout &amp; GET /v1/optout/:ap_id</h2>
    <p>
      <code>GET /v1/optout/:ap_id</code> checks whether an actor is currently opted out
      (<code>{"actor": "...", "optedOut": true|false}</code>).
    </p>
    <p>
      <code>POST /v1/optout</code> records an opt-out and <strong>requires a valid HTTP Signature</strong>
      where the signing actor matches the <code>"actor"</code> field in the JSON body (anti-spoofing rule).
      See <a href="/docs/activitypub#http-signatures">HTTP Signatures</a> for signing requirements.
    </p>
    #{code_block("json", """
    {
      "actor": "https://mastodon.example/users/dave"
    }
    """)}

    <h2 id="crawl-budgets-summary">Crawling, budgets &amp; peer summaries</h2>
    <div class="endpoint">
      <div class="ep-head"><span class="method post">POST</span><code>/v1/crawl</code></div>
      <p>
        Queues a polite background crawl for an actor (<code>{"actor": "@alice@mastodon.social"}</code> or
        <code>{"url": "https://mastodon.social/users/alice"}</code>). Deduplicated for 5 minutes; enforces
        SSRF protection, opt-outs, and daily host budgets. Returns <code>202 Accepted</code> or <code>422</code>.
      </p>
    </div>
    <div class="endpoint">
      <div class="ep-head"><span class="method get">GET</span><code>/v1/budgets</code> &amp; <code>/v1/budgets/:host</code></div>
      <p>
        Unauthenticated, read-only visibility into today&rsquo;s crawl budget usage per host
        (<code>used</code>, <code>limit</code>, <code>remaining</code>, <code>exhausted</code>).
      </p>
    </div>
    <div class="endpoint">
      <div class="ep-head"><span class="method get">GET</span><code>/v1/summary</code></div>
      <p>
        Publishes a k-anonymised aggregate topic and language distribution for peer Amic aggregators.
        Actor IDs and social edges never cross this boundary; small hosts below the k-anonymity floor
        are bucketed into <code>"other"</code>.
      </p>
    </div>
    """

    render(:http_api, body)
  end

  @doc """
  Render the FEP-7e9f & ActivityPub documentation page (`/docs/activitypub`).
  """
  @spec activitypub_html() :: String.t()
  def activitypub_html do
    origin = Meta.public_origin()
    actor_id = Router.aggregator_id()
    host = origin_host(origin)

    body = """
    <div class="doc-hero">
      <div class="eyebrow">Federation Protocol</div>
      <h1>FEP-7e9f &amp; ActivityPub</h1>
      <p class="lead">
        Amic is the reference implementation of <strong>FEP-7e9f: Federated subscription suggestions</strong>.
        It uses standard ActivityPub actors, collections, inbox delivery, and HTTP Signatures &mdash;
        degrading gracefully on servers that do not know the extension.
      </p>
    </div>

    <h2 id="namespace">1. Namespace &amp; graceful degradation</h2>
    <p>
      The JSON-LD namespace URI is <code>https://w3id.org/fep/7e9f#</code> (versionless and stable;
      additive properties are introduced in place, and unknown terms must be ignored).
    </p>
    <p>
      The aggregator actor advertises <code>"type": ["Service", "amic:Aggregator"]</code> so existing
      ActivityPub software (such as Mastodon) resolves its actor document and public key normally without
      needing FEP-7e9f support.
    </p>

    <h2 id="discovering-aggregator">2. Discovering the aggregator (WebFinger, NodeInfo 2.1 &amp; FEP-844e)</h2>
    <p>
      Peers and clients can discover this node in three standard ways:
    </p>
    <ul>
      <li><strong>NodeInfo 2.1 (FEP-f1d5):</strong> <code>GET #{escape_html(origin)}/.well-known/nodeinfo</code> &rarr; <code>GET #{escape_html(origin)}/nodeinfo/2.1</code> for server-level metadata, supported FEPs, and API links.</li>
      <li><strong>WebFinger:</strong> <code>GET #{escape_html(origin)}/.well-known/webfinger?resource=acct:amic@#{escape_html(host)}</code>.</li>
      <li><strong>Actor &amp; FEP-844e Capability Discovery:</strong> <code>GET #{escape_html(actor_id)}</code> with <code>Accept: application/activity+json</code> returns the <code>amic:Aggregator</code> document including FEP-844e <code>generator.implements</code>:</li>
    </ul>
    #{code_block("bash", """
    curl -sS -H 'Accept: application/activity+json' #{actor_id}
    """)}
    #{code_block("json", """
    {
      "@context": [
        "https://www.w3.org/ns/activitystreams",
        "https://w3id.org/security/v1",
        "https://w3id.org/fep/7e9f",
        {
          "implements": {
            "@id": "https://w3id.org/fep/844e/implements",
            "@type": "@id",
            "@container": "@set"
          }
        }
      ],
      "id": "#{actor_id}",
      "type": ["Service", "amic:Aggregator"],
      "preferredUsername": "amic",
      "name": "Amic",
      "summary": "<p>Federated subscription suggestions.</p>",
      "inbox": "#{actor_id}/inbox",
      "outbox": "#{actor_id}/outbox",
      "followers": "#{actor_id}/followers",
      "generator": {
        "type": "Application",
        "name": "Amic",
        "url": "https://codeberg.org/amic/amic",
        "implements": [
          {"href": "https://w3id.org/fep/7e9f", "name": "FEP-7e9f: Federated subscription suggestions"},
          {"href": "https://w3id.org/fep/844e", "name": "FEP-844e: Capability discovery"},
          {"href": "https://w3id.org/fep/f1d5", "name": "FEP-f1d5: NodeInfo in Fediverse Software"},
          {"href": "https://datatracker.ietf.org/doc/html/draft-cavage-http-signatures-12", "name": "HTTP Signatures (draft-cavage-http-signatures-12)"}
        ]
      },
      "publicKey": {
        "id": "#{actor_id}#main-key",
        "owner": "#{actor_id}",
        "publicKeyPem": "-----BEGIN PUBLIC KEY-----\\n...\\n-----END PUBLIC KEY-----\\n"
      },
      "amic:queryEndpoint": "#{origin}/v1/suggestions",
      "amic:supportedLanguages": ["ca", "en", "es", "..."],
      "amic:supportedSubjects": ["rust", "elixir", "fediverse", "..."],
      "amic:vocabularyRevision": 1
    }
    """)}

    <h2 id="inbox-delivery">3. Inbox delivery (REQUIRED FEP-7e9f path)</h2>
    <p>
      Deliver signed ActivityPub activities via <code>POST #{escape_html(actor_id)}/inbox</code>
      (also mounted at <code>POST #{escape_html(origin)}/inbox</code>). Every inbox delivery
      <strong>MUST</strong> carry a valid HTTP Signature.
    </p>

    <div class="table-wrap">
      <table>
        <thead>
          <tr><th>Activity</th><th>Object</th><th>Effect</th></tr>
        </thead>
        <tbody>
          <tr>
            <td><code>Create</code></td>
            <td><code>amic:SuggestionRequest</code></td>
            <td>Generates suggestions, queues a signed <code>Create</code> wrapping <code>amic:SuggestionCollection</code> to the requester&rsquo;s inbox, and responds <code>202 Accepted</code>.</td>
          </tr>
          <tr>
            <td><code>Create</code></td>
            <td><code>amic:OptOut</code></td>
            <td>Records the opt-out (only when signer == <code>object.actor</code>) and responds <code>202 Accepted</code>.</td>
          </tr>
          <tr>
            <td><code>Follow</code></td>
            <td>Aggregator actor</td>
            <td>Queues a signed <code>Accept</code> activity back to the follower and responds <code>202 Accepted</code>.</td>
          </tr>
          <tr>
            <td><code>Undo</code></td>
            <td><code>Follow</code></td>
            <td>Records unfollow and responds <code>202 Accepted</code>.</td>
          </tr>
        </tbody>
      </table>
    </div>

    <h3 id="request-activity">Requesting suggestions via inbox</h3>
    #{code_block("json", """
    {
      "@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/fep/7e9f"],
      "type": "Create",
      "actor": "https://mastodon.example/users/alice",
      "to": "#{actor_id}",
      "object": {
        "type": "amic:SuggestionRequest",
        "personOfInterest": "https://mastodon.example/users/alice",
        "languages": ["ca", "en"],
        "subjects": ["rust", "elixir"],
        "excludeBlocked": true,
        "limit": 10
      }
    }
    """)}
    <p>
      Amic delivers the resulting <code>amic:SuggestionCollection</code> back to Alice&rsquo;s inbox
      wrapped in a signed <code>Create</code> activity signed by
      <code>#{escape_html(actor_id)}#main-key</code>. Even if no suggestions can be produced, Amic still
      delivers a collection with <code>"totalItems": 0</code> and <code>"orderedItems": []</code> so
      clients can distinguish empty results from delivery failure.
    </p>

    <h3 id="optout-activity">Opting out via inbox</h3>
    #{code_block("json", """
    {
      "@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/fep/7e9f"],
      "type": "Create",
      "actor": "https://mastodon.example/users/dave",
      "to": "#{actor_id}",
      "object": {
        "type": "amic:OptOut",
        "actor": "https://mastodon.example/users/dave"
      }
    }
    """)}
    <p>
      Amic also honours <code>"amic:optedOut": true</code> directly on an actor&rsquo;s ActivityPub
      document during crawls, so an actor can opt out across all conforming aggregators without
      contacting each one individually.
    </p>

    <h2 id="http-signatures">4. HTTP Signatures &amp; authorization</h2>
    <p>
      Amic verifies HTTP Signatures (<code>rsa-sha256</code>) in two separate steps:
    </p>
    <ol class="steps">
      <li>
        <strong>Cryptographic verification:</strong> Amic parses the <code>Signature</code> header,
        fetches the public key at <code>keyId</code> (cached on success), validates the
        <code>Date</code> header is within <strong>&plusmn;5 minutes (300 seconds)</strong> to prevent
        replays, checks <code>Digest: SHA-256=&lt;base64&gt;</code> against the raw request body, and
        verifies the RSA signature.
      </li>
      <li>
        <strong>Policy authorization:</strong>
        <ul>
          <li><code>amic:OptOut</code>: <code>signer</code> MUST equal <code>actor</code> (otherwise <code>403 optout_actor_mismatch</code>).</li>
          <li><code>amic:SuggestionRequest</code> / <code>GET /v1/graph/:ap_id</code>: Allowed if <code>signer == personOfInterest</code>, or if <code>personOfInterest</code> is marked <code>discoverable: true</code>. Otherwise rejected with <code>401</code>/<code>403</code>.</li>
        </ul>
      </li>
    </ol>

    <p>Required signed headers in the <code>Signature</code> header&rsquo;s <code>headers="..."</code> parameter:</p>
    <div class="table-wrap">
      <table>
        <thead>
          <tr><th>HTTP Method</th><th>Required signed headers</th></tr>
        </thead>
        <tbody>
          <tr><td><code>POST</code>, <code>PUT</code>, <code>PATCH</code></td><td><code>(request-target) host date digest</code></td></tr>
          <tr><td><code>GET</code>, <code>DELETE</code></td><td><code>(request-target) host date</code></td></tr>
        </tbody>
      </table>
    </div>

    <p>Example <code>Signature</code> and <code>Digest</code> headers for a <code>POST</code>:</p>
    #{code_block("http", """
    POST /actor/inbox HTTP/1.1
    Host: #{host}
    Date: Fri, 18 Dec 2026 12:00:00 GMT
    Digest: SHA-256=47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=
    Content-Type: application/activity+json
    Signature: keyId="https://mastodon.example/users/alice#main-key",algorithm="rsa-sha256",headers="(request-target) host date digest",signature="<base64>"
    """)}

    <h2 id="local-actor-endpoints">5. Per-user ActivityPub endpoints</h2>
    <p>
      Local accounts registered on this node are full ActivityPub actors discoverable via WebFinger
      (<code>acct:&lt;username&gt;@#{escape_html(host)}</code>):
    </p>
    <ul>
      <li><code>GET /users/:username</code> and <code>GET /@:username</code> &mdash; Actor JSON-LD (or HTML profile for browsers)</li>
      <li><code>POST /users/:username/inbox</code> &mdash; Signed S2S inbox (<code>Follow</code>, <code>Accept</code>, <code>Undo</code>)</li>
      <li><code>GET /users/:username/outbox</code> &mdash; Published notes (<code>OrderedCollection</code>)</li>
      <li><code>GET /users/:username/followers</code> &amp; <code>/following</code> &mdash; Social graph collections</li>
      <li><code>GET /users/:username/statuses/:status_id</code> &mdash; Individual published <code>Note</code></li>
    </ul>
    """

    render(:activitypub, body)
  end

  @doc """
  Render the Fediverse Users & Instance Admins guide (`/docs/fediverse-guide`).
  """
  @spec fediverse_guide_html() :: String.t()
  def fediverse_guide_html do
    origin = Meta.public_origin()
    actor_id = Router.aggregator_id()
    host = origin_host(origin)
    ua = Client.default_user_agent()

    body = """
    <div class="doc-hero">
      <div class="eyebrow">Community &amp; Operations</div>
      <h1>For Fediverse Users &amp; Instance Admins</h1>
      <p class="lead">
        Everything you need to know about privacy, opting out, crawler identification,
        <code>robots.txt</code>, Authorised Fetch, and auditing Amic&rsquo;s footprint on your server.
      </p>
    </div>

    <h2 id="for-users">For Fediverse Users</h2>

    <h3 id="what-data">What data does Amic use (and not use)?</h3>
    <ul>
      <li>
        <strong>Public data only:</strong> Amic only reads publicly addressable ActivityPub documents
        (actor profiles, public following/followers collections, and public posts). Direct messages,
        followers-only posts, and unlisted/private content are never used.
      </li>
      <li>
        <strong>No stored post bodies:</strong> When Amic profiles your topics and languages, it extracts
        BCP 47 language tags, topic weights, and content hashes and discards the post text. Raw post
        bodies are never written to the database.
      </li>
      <li>
        <strong>No public exposure of private graphs:</strong> If your account has
        <code>discoverable: false</code> (off by default on many instances unless you opt in to directory
        listing), third parties cannot request your graph or suggestions, and you will not be suggested
        to others. You can still view <em>your own</em> graph by signing in with your Fediverse account.
      </li>
    </ul>

    <h3 id="how-to-opt-out">How to opt out of Amic</h3>
    <p>
      You can exclude yourself from all Amic suggestions at any time &mdash; without deleting posts,
      leaving your instance, or giving a reason &mdash; in any of three ways:
    </p>
    <ol class="steps">
      <li>
        <strong>In your Fediverse profile settings (easiest):</strong> Turn off
        <em>&ldquo;List this account on the directory / Make account discoverable&rdquo;</em>
        (sets <code>discoverable: false</code> on your ActivityPub actor). Amic refuses to suggest
        non-discoverable actors or serve their graph to third parties.
      </li>
      <li>
        <strong>Via your actor document:</strong> If your server supports custom JSON-LD properties,
        set <code>"amic:optedOut": true</code> on your actor document.
      </li>
      <li>
        <strong>Direct signed opt-out:</strong> Deliver a signed <code>Create</code> wrapping
        <code>amic:OptOut</code> to <code>#{escape_html(actor_id)}/inbox</code> or send a signed
        <code>POST #{escape_html(origin)}/v1/optout</code>.
      </li>
    </ol>
    <p>Verify your opt-out status anytime (no authentication required):</p>
    #{code_block("bash", """
    curl -sS "#{origin}/v1/optout/https%3A%2F%2Fmastodon.example%2Fusers%2Fyou"
    """)}

    <h3 id="better-suggestions">Tips for better suggestions</h3>
    <ul>
      <li>
        <strong>Sign in with Fediverse OAuth</strong> on <a href="/login">/login</a> if your instance
        hides following lists from crawlers or if your profile is non-discoverable &mdash; live daily
        self-import keeps your own follows and recent 100 public posts up to date securely.
      </li>
      <li>
        <strong>Filter by language</strong> (e.g. <code>ca, en</code>) to focus suggestions on languages
        you read.
      </li>
      <li>
        <strong>Curious why someone wasn&rsquo;t suggested?</strong> Check
        <code>GET /v1/why-not/&lt;your-id&gt;/&lt;their-id&gt;</code> to see the exact reason (already
        followed, opted out, not discoverable, language mismatch, outside 2-hop neighbourhood, etc.).
      </li>
    </ul>

    <hr class="doc-sep">

    <h2 id="for-admins">For Instance Admins</h2>

    <h3 id="identifying-amic">Identifying Amic traffic</h3>
    <p>Every outbound HTTP request from Amic identifies itself transparently:</p>
    <div class="table-wrap">
      <table>
        <tbody>
          <tr><th>User-Agent</th><td><code>#{escape_html(ua)}</code></td></tr>
          <tr><th>Actor &amp; Signing Key</th><td><code>#{escape_html(actor_id)}#main-key</code></td></tr>
          <tr><th>WebFinger</th><td><code>acct:amic@#{escape_html(host)}</code></td></tr>
          <tr><th>Actor Type</th><td><code>["Service", "amic:Aggregator"]</code></td></tr>
        </tbody>
      </table>
    </div>

    <div class="callout good">
      <strong>Authorised Fetch / Secure Mode compatible:</strong>
      Amic signs all background crawls, actor/key fetches, and inbox deliveries with its persistent
      3072-bit RSA key advertised at <code>#{escape_html(actor_id)}</code>. Strict Mastodon instances
      with Authorised Fetch enabled can verify every request cleanly.
    </div>

    <h3 id="politeness">Politeness &amp; rate-limiting guarantees</h3>
    <ul>
      <li>
        <strong>Per-host rate limit:</strong> At most <strong>1 request per second per host</strong>
        by default (slower if your <code>robots.txt</code> specifies a higher <code>Crawl-delay</code>).
      </li>
      <li>
        <strong>Persistent daily host budget:</strong> Every host has a persistent cross-run daily
        request budget (default <strong>500 requests/day/host</strong>). Budgets are stored in PostgreSQL
        and fail closed: restarting a job never resets a host&rsquo;s daily allowance.
      </li>
      <li>
        <strong>Resumable backoff:</strong> If your instance returns <code>429 Too Many Requests</code>
        or <code>5xx</code>, Amic defers the URL with exponential backoff rather than retrying in a tight loop.
      </li>
      <li>
        <strong><code>robots.txt</code> compliance:</strong> Amic fetches and respects
        <code>/robots.txt</code> rules and <code>Crawl-delay</code> for user-agent <code>amic</code>
        (and <code>*</code>).
      </li>
    </ul>

    <h3 id="audit-budgets">Auditing Amic&rsquo;s crawl budget on your instance</h3>
    <p>
      You do not need an API key to inspect how many requests Amic has made to your host today:
    </p>
    #{code_block("bash", """
    # Check a specific host:
    curl -sS #{origin}/v1/budgets/mastodon.example

    # Or view all hosts with activity today:
    curl -sS #{origin}/v1/budgets
    """)}
    #{code_block("json", """
    {
      "host": "mastodon.example",
      "used": 42,
      "limit": 500,
      "remaining": 458,
      "exhausted": false
    }
    """)}

    <h3 id="robots-control">Slowing down or blocking Amic via <code>robots.txt</code></h3>
    <p>
      To ask Amic to crawl your instance more slowly, set a <code>Crawl-delay</code> in your
      <code>/robots.txt</code>:
    </p>
    #{code_block("text", """
    User-agent: amic
    Crawl-delay: 5
    """)}
    <p>To prevent Amic from crawling your instance entirely:</p>
    #{code_block("text", """
    User-agent: amic
    Disallow: /
    """)}

    <h3 id="federating-with-amic">Integrating or federating with Amic</h3>
    <ul>
      <li>
        <strong>Client / instance integration:</strong> Point your recommendation UI at
        <code>POST #{escape_html(origin)}/v1/suggestions</code> (for discoverable actors or signed
        requests) or send signed FEP-7e9f <code>Create</code> activities to
        <code>#{escape_html(actor_id)}/inbox</code>.
      </li>
      <li>
        <strong>Peer aggregators:</strong> Running your own Amic instance? Fetch
        <code>GET #{escape_html(origin)}/v1/summary</code> to consume k-anonymised aggregate topic and
        language distributions without exchanging any actor IDs or social edges.
      </li>
    </ul>
    """

    render(:fediverse_guide, body)
  end

  # --- Shared layout & helpers ----------------------------------------------

  defp render(slug, content_html) do
    page = Enum.find(@pages, &(&1.slug == slug))
    idx = Enum.find_index(@pages, &(&1.slug == slug))
    prev_page = if idx > 0, do: Enum.at(@pages, idx - 1), else: nil
    next_page = Enum.at(@pages, idx + 1)

    title = "#{page.short} — Docs"

    meta_tags =
      Meta.tags(title, page.path, description: page.description)

    sidebar_links =
      Enum.map_join(@pages, "\n", fn p ->
        cls = if p.slug == slug, do: ~S( class="active"), else: ""
        ~s(<a href="#{p.path}"#{cls}>#{escape_html(p.label)}</a>)
      end)

    pager_html = render_pager(prev_page, next_page)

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
    <style>#{css()}</style>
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
        <a href="/docs" class="active">Docs</a>
        <a href="/account" id="nav-account" style="display:none">Account</a>
        <a href="/admin" id="nav-admin" style="display:none">Admin</a>
        <a href="/login" id="nav-login">Sign in</a>
        <a href="/register" id="nav-register">Register</a>
        <button type="button" id="nav-logout" class="link" style="display:none">Sign out</button>
      </nav>
    </header>

    <div class="docs-shell">
      <aside class="docs-sidebar" aria-label="Documentation sections">
        <div class="side-title">Documentation</div>
        <nav class="side-nav">
          #{sidebar_links}
        </nav>
        <div class="side-title" style="margin-top:24px">Quick links</div>
        <nav class="side-nav">
          <a href="/">Try the Graph GUI</a>
          <a href="/actor">Aggregator Actor JSON</a>
          <a href="/v1/budgets">Live Crawl Budgets</a>
        </nav>
      </aside>

      <article class="docs-content">
        #{content_html}
        #{pager_html}
      </article>
    </div>

    <script>#{js()}</script>
    </body>
    </html>
    """
  end

  defp render_pager(nil, nil), do: ""

  defp render_pager(prev_page, next_page) do
    prev_html =
      if prev_page do
        ~s(<a class="pager-link prev" href="#{prev_page.path}"><span>&larr; Previous</span><strong>#{escape_html(prev_page.short)}</strong></a>)
      else
        ~S(<span></span>)
      end

    next_html =
      if next_page do
        ~s(<a class="pager-link next" href="#{next_page.path}"><span>Next &rarr;</span><strong>#{escape_html(next_page.short)}</strong></a>)
      else
        ~S(<span></span>)
      end

    """
    <nav class="doc-pager" aria-label="Page navigation">
      #{prev_html}
      #{next_html}
    </nav>
    """
  end

  defp code_block(lang, code) do
    trimmed = String.trim(code)

    """
    <div class="code-wrap">
      <div class="code-bar">
        <span class="code-lang">#{escape_html(lang)}</span>
        <button type="button" class="copy-btn">Copy</button>
      </div>
      <pre><code>#{escape_html(trimmed)}</code></pre>
    </div>
    """
  end

  defp origin_host(origin) do
    case URI.parse(origin) do
      %URI{host: <<_::utf8, _::binary>> = host} -> host
      _ -> "amic.example"
    end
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
      --node: #5f6b7a;
      --radius: 10px;
    }
    * { box-sizing: border-box; }
    html, body { margin: 0; padding: 0; }
    body {
      background: var(--bg);
      color: var(--text);
      font: 15px/1.65 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto,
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
      gap: 16px;
      background: var(--panel);
      flex-wrap: wrap;
    }
    header .brand { display: flex; align-items: center; gap: 12px; }
    header .logo { width: 28px; height: 28px; display: block; flex-shrink: 0; }
    header h1 { font-size: 19px; margin: 0; font-weight: 600; letter-spacing: -0.01em; }
    header h1 a { color: var(--text); text-decoration: none; }
    header .tag { color: var(--muted); font-size: 13px; }
    header nav { display: flex; align-items: center; gap: 14px; font-size: 13px; flex-wrap: wrap; }
    header nav a, header nav button.link {
      color: var(--muted); text-decoration: none; background: none; border: none;
      padding: 0; font: inherit; cursor: pointer; width: auto;
    }
    header nav a:hover, header nav button.link:hover { color: var(--text); }
    header nav a.active { color: var(--accent); font-weight: 600; }

    .docs-shell {
      max-width: 1180px;
      margin: 0 auto;
      padding: 32px;
      display: grid;
      grid-template-columns: 230px minmax(0, 1fr);
      gap: 36px;
      align-items: start;
    }
    .docs-sidebar {
      position: sticky;
      top: 84px;
      background: var(--panel);
      border: 1px solid var(--border);
      border-radius: var(--radius);
      padding: 18px;
    }
    .side-title {
      font-size: 11px;
      text-transform: uppercase;
      letter-spacing: 0.08em;
      color: var(--muted);
      font-weight: 600;
      margin-bottom: 10px;
    }
    .side-nav { display: flex; flex-direction: column; gap: 4px; }
    .side-nav a {
      color: var(--muted);
      text-decoration: none;
      font-size: 14px;
      padding: 7px 10px;
      border-radius: 7px;
      border: 1px solid transparent;
      transition: background .12s, color .12s, border-color .12s;
    }
    .side-nav a:hover { color: var(--text); background: var(--panel-2); }
    .side-nav a.active {
      color: var(--accent);
      background: rgba(79,156,249,.1);
      border-color: rgba(79,156,249,.3);
      font-weight: 600;
    }

    .docs-content {
      background: var(--panel);
      border: 1px solid var(--border);
      border-radius: var(--radius);
      padding: 32px 36px;
      min-width: 0;
    }
    .doc-hero { margin-bottom: 26px; padding-bottom: 20px; border-bottom: 1px solid var(--border); }
    .doc-hero .eyebrow {
      font-size: 12px;
      text-transform: uppercase;
      letter-spacing: 0.08em;
      color: var(--accent);
      font-weight: 600;
      margin-bottom: 6px;
    }
    .doc-hero h1 { font-size: 28px; line-height: 1.25; margin: 0 0 10px; letter-spacing: -0.02em; }
    .doc-hero .lead { font-size: 16px; color: #c9d1d9; margin: 0; }

    .docs-content h2 {
      font-size: 20px;
      margin: 30px 0 12px;
      padding-bottom: 6px;
      border-bottom: 1px solid var(--border);
      letter-spacing: -0.01em;
    }
    .docs-content h3 { font-size: 16px; margin: 22px 0 8px; color: var(--text); }
    .docs-content p { margin: 0 0 14px; color: #d0d7de; }
    .docs-content ul, .docs-content ol { margin: 0 0 16px; padding-left: 22px; color: #d0d7de; }
    .docs-content li { margin: 6px 0; }
    .docs-content a { color: var(--accent); text-decoration: none; }
    .docs-content a:hover { text-decoration: underline; }
    .docs-content code {
      font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
      font-size: 0.9em;
      background: var(--panel-2);
      border: 1px solid var(--border);
      border-radius: 5px;
      padding: 1px 5px;
      color: #c9e2ff;
    }
    .doc-sep { border: 0; border-top: 1px solid var(--border); margin: 32px 0; }

    .card-grid {
      display: grid;
      grid-template-columns: repeat(2, minmax(0, 1fr));
      gap: 14px;
      margin: 0 0 24px;
    }
    .doc-card {
      display: block;
      background: var(--panel-2);
      border: 1px solid var(--border);
      border-radius: var(--radius);
      padding: 18px;
      text-decoration: none !important;
      transition: border-color .15s, transform .15s;
    }
    .doc-card:hover { border-color: var(--accent); transform: translateY(-1px); }
    .doc-card .card-kicker {
      font-size: 11px;
      text-transform: uppercase;
      letter-spacing: 0.07em;
      color: var(--accent);
      font-weight: 600;
      margin-bottom: 4px;
    }
    .doc-card h3 { margin: 0 0 6px; font-size: 16px; color: var(--text); }
    .doc-card p { margin: 0; font-size: 13px; color: var(--muted); line-height: 1.5; }

    .callout {
      border-radius: 8px;
      padding: 14px 16px;
      margin: 18px 0;
      font-size: 14px;
      line-height: 1.55;
    }
    .callout.info {
      background: rgba(79,156,249,.1);
      border: 1px solid rgba(79,156,249,.35);
      color: #c9e2ff;
    }
    .callout.good {
      background: rgba(63,185,80,.1);
      border: 1px solid rgba(63,185,80,.35);
      color: #aff5b4;
    }

    .table-wrap { overflow-x: auto; margin: 14px 0 20px; }
    table {
      width: 100%;
      border-collapse: collapse;
      font-size: 14px;
      background: var(--bg);
      border: 1px solid var(--border);
      border-radius: 8px;
      overflow: hidden;
    }
    th, td {
      text-align: left;
      padding: 10px 12px;
      border-bottom: 1px solid var(--border);
      vertical-align: top;
    }
    th {
      background: var(--panel-2);
      color: var(--muted);
      font-size: 12px;
      text-transform: uppercase;
      letter-spacing: 0.05em;
      font-weight: 600;
    }
    tr:last-child td, tr:last-child th { border-bottom: none; }

    .code-wrap {
      background: var(--bg);
      border: 1px solid var(--border);
      border-radius: 8px;
      margin: 14px 0 18px;
      overflow: hidden;
    }
    .code-bar {
      display: flex;
      justify-content: space-between;
      align-items: center;
      padding: 6px 12px;
      background: var(--panel-2);
      border-bottom: 1px solid var(--border);
    }
    .code-lang {
      font-size: 11px;
      text-transform: uppercase;
      letter-spacing: 0.06em;
      color: var(--muted);
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
    }
    .copy-btn {
      background: var(--bg);
      color: var(--muted);
      border: 1px solid var(--border);
      border-radius: 6px;
      padding: 3px 9px;
      font-size: 11px;
      font-weight: 500;
      cursor: pointer;
    }
    .copy-btn:hover { color: var(--text); border-color: var(--accent); }
    .code-wrap pre {
      margin: 0;
      padding: 14px 16px;
      overflow-x: auto;
      font: 13px/1.55 ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
      color: var(--text);
    }
    .code-wrap pre code {
      background: none;
      border: none;
      padding: 0;
      color: inherit;
      font-size: inherit;
    }

    .endpoint {
      background: var(--panel-2);
      border: 1px solid var(--border);
      border-radius: 8px;
      padding: 14px 16px;
      margin: 12px 0;
    }
    .endpoint p { margin: 8px 0 0; font-size: 14px; }
    .ep-head { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
    .method {
      display: inline-block;
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
      font-size: 11px;
      font-weight: 700;
      padding: 2px 7px;
      border-radius: 5px;
      letter-spacing: 0.04em;
    }
    .method.get { background: rgba(63,185,80,.15); color: #7ee787; border: 1px solid rgba(63,185,80,.4); }
    .method.post { background: rgba(79,156,249,.15); color: #a8d1ff; border: 1px solid rgba(79,156,249,.4); }

    .dot {
      display: inline-block;
      width: 10px;
      height: 10px;
      border-radius: 50%;
      vertical-align: middle;
      margin-right: 4px;
    }
    .dot.seed { background: var(--accent); }
    .dot.followed { background: var(--followed); }
    .dot.good { background: var(--good); }
    .dot.node { background: var(--node); }

    .doc-pager {
      display: grid;
      grid-template-columns: 1fr 1fr;
      gap: 14px;
      margin-top: 34px;
      padding-top: 22px;
      border-top: 1px solid var(--border);
    }
    .pager-link {
      display: flex;
      flex-direction: column;
      gap: 3px;
      background: var(--panel-2);
      border: 1px solid var(--border);
      border-radius: 8px;
      padding: 12px 14px;
      text-decoration: none !important;
    }
    .pager-link:hover { border-color: var(--accent); }
    .pager-link span { font-size: 12px; color: var(--muted); }
    .pager-link strong { font-size: 14px; color: var(--text); }
    .pager-link.next { text-align: right; }

    @media (max-width: 900px) {
      header { padding: 14px 20px; }
      .docs-shell { grid-template-columns: 1fr; padding: 20px; gap: 20px; }
      .docs-sidebar { position: static; }
      .docs-content { padding: 22px 20px; }
      .card-grid { grid-template-columns: 1fr; }
      .doc-pager { grid-template-columns: 1fr; }
    }
    """
  end

  defp js do
    """
    (function () {
      var csrf = null;
      var loutBtn = document.getElementById('nav-logout');
      function updateNav(d) {
        var acct = document.getElementById('nav-account');
        var adm = document.getElementById('nav-admin');
        var lin = document.getElementById('nav-login');
        var reg = document.getElementById('nav-register');
        if (d && d.authenticated && d.user) {
          csrf = d.csrf_token || null;
          if (acct) { acct.style.display = ''; acct.textContent = '@' + d.user.username; }
          if (adm) { adm.style.display = d.user.role === 'admin' ? '' : 'none'; }
          if (lin) { lin.style.display = 'none'; }
          if (reg) { reg.style.display = 'none'; }
          if (loutBtn) { loutBtn.style.display = ''; }
        }
      }
      if (loutBtn) {
        loutBtn.addEventListener('click', function () {
          fetch('/v1/auth/logout', { method: 'POST', headers: { 'x-csrf-token': csrf || '' } })
            .then(function () { window.location.href = '/'; });
        });
      }
      fetch('/v1/me', { headers: { accept: 'application/json' } })
        .then(function (r) { return r.json(); })
        .then(updateNav)
        .catch(function () {});

      document.querySelectorAll('.copy-btn').forEach(function (btn) {
        btn.addEventListener('click', function () {
          var code = btn.closest('.code-wrap').querySelector('pre code');
          if (!code) { return; }
          var text = code.textContent;
          if (navigator.clipboard && navigator.clipboard.writeText) {
            navigator.clipboard.writeText(text).then(function () {
              btn.textContent = 'Copied';
              setTimeout(function () { btn.textContent = 'Copy'; }, 1500);
            });
          }
        });
      });
    })();
    """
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
