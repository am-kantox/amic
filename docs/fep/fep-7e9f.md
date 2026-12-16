---
slug: "7e9f"
authors: [Amic contributors <amic@example.org>]
status: DRAFT
dateReceived: 2026-12-12
discussionsTo: https://socialhub.activitypub.rocks/t/fep-7e9f-federated-subscription-suggestions
---
# FEP-7e9f: Federated subscription suggestions


## Summary

In the Fediverse, "friendship" is subscription. Discovering who to subscribe to
is nonetheless left to manual browsing, word of mouth, or a local instance's
recommendation algorithm — none of which cross instance boundaries.

This proposal defines a way for an ActivityPub service to answer the question
*"who should this actor subscribe to next, and why?"* using a graph built from
public subscription data, and to expose that answer in a machine-readable form.

It introduces:

- an **`amic:Aggregator`** actor type, which instances and clients can address;
- a **`amic:SuggestionRequest`** object carrying a person of interest, language
  preferences, and subject-matter preferences;
- an **`amic:SuggestionCollection`** response, with per-suggestion reasons and
  a confidence value;
- an **`amic:OptOut`** mechanism, so an actor can be excluded from all
  suggestions without leaving the Fediverse.

The design is deliberately modest: it uses only existing ActivityPub mechanics
(actors, collections, inbox delivery), adds no new cryptographic primitives, and
degrades gracefully — an implementation that does not understand these types
sees an ordinary actor and an ordinary collection.


## Motivation

Existing recommendation surfaces in the Fediverse are instance-local. A person
on a small instance sees suggestions drawn from a corpus that may contain only a
few thousand accounts, and a person on a large instance is pushed toward
already-popular accounts. Neither reflects the network as a whole.

Meanwhile the data needed for good suggestions is public: subscription lists are
public by default, and post subject matter is inferable from public posts. What
is missing is a standard way to *ask* for suggestions and to *receive* them.

Without a standard, every client that wants suggestions must build its own
crawler and its own graph. That is both wasteful and impolite — N clients
crawling the same instances multiplies load on servers that did not ask for it.
A shared, queryable aggregator is the polite alternative.


## Requirements

The key words “MUST”, “MUST NOT”, “REQUIRED”, “SHOULD”, “SHOULD NOT”, “MAY”, and
“OPTIONAL” in this document are to be interpreted as described in [RFC-2119].


## Namespace

The namespace URI is `https://w3id.org/fep/7e9f#`.

Implementations MUST use the `amic` prefix for the terms defined here:

```json
{
  "@context": [
    "https://www.w3.org/ns/activitystreams",
    {
      "amic": "https://w3id.org/fep/7e9f#",
      "Aggregator": "amic:Aggregator",
      "SuggestionRequest": "amic:SuggestionRequest",
      "SuggestionCollection": "amic:SuggestionCollection",
      "Suggestion": "amic:Suggestion",
      "OptOut": "amic:OptOut",
      "personOfInterest": {"@id": "amic:personOfInterest", "@type": "@id"},
      "languages": {"@id": "amic:languages", "@container": "@set"},
      "subjects": {"@id": "amic:subjects", "@container": "@set"},
      "excludeBlocked": "amic:excludeBlocked",
      "limit": "amic:limit",
      "suggestion": {"@id": "amic:suggestion", "@type": "@id"},
      "reason": "amic:reason",
      "confidence": "amic:confidence",
      "aggregator": {"@id": "amic:aggregator", "@type": "@id"},
      "optedOut": "amic:optedOut",
      "supportedLanguages": {"@id": "amic:supportedLanguages", "@container": "@set"},
      "supportedSubjects": {"@id": "amic:supportedSubjects", "@container": "@set"},
      "queryEndpoint": {"@id": "amic:queryEndpoint", "@type": "@id"},
      "vocabularyRevision": "amic:vocabularyRevision"
    }
  ]
}
```


## The `amic:Aggregator` actor

An aggregator is an ActivityPub actor of type `amic:Aggregator`. Implementations
SHOULD also include the standard ActivityStreams `Service` type, using a type
array, so existing servers can resolve its actor and signing key without
understanding this extension. It has an `id`, `inbox`, `outbox`, `followers`,
and a `publicKey`.

```json
{
  "@context": [
    "https://www.w3.org/ns/activitystreams",
    "https://w3id.org/security/v1",
    "https://w3id.org/fep/7e9f"
  ],
  "id": "https://amic.example/actor",
  "type": ["Service", "amic:Aggregator"],
  "preferredUsername": "amic",
  "name": "Amic",
  "summary": "<p>Federated subscription suggestions.</p>",
  "inbox": "https://amic.example/actor/inbox",
  "outbox": "https://amic.example/actor/outbox",
  "followers": "https://amic.example/actor/followers",
  "publicKey": {
    "id": "https://amic.example/actor#main-key",
    "owner": "https://amic.example/actor",
    "publicKeyPem": "-----BEGIN PUBLIC KEY-----\n...\n-----END PUBLIC KEY-----\n"
  },
  "amic:supportedLanguages": ["ca", "en", "es"],
  "amic:supportedSubjects": ["rust", "elixir", "fediverse", "music", "cooking"]
}
```

`amic:supportedLanguages` and `amic:supportedSubjects` are OPTIONAL. They let a
client discover what an aggregator can work with before sending a request. An
aggregator that omits them MUST accept any language or subject and MAY return
fewer results.

An aggregator MAY answer unauthenticated `SuggestionRequest` queries on an
optional `amic:queryEndpoint` when the `personOfInterest` is marked
`discoverable: true`. For non-discoverable actors, and for all ActivityPub
`inbox` deliveries, the aggregator MUST verify the HTTP Signature. It MAY
rate-limit per client.


## The `amic:SuggestionRequest` object

A request names a person of interest, optional language preferences, and
optional subject preferences.

```json
{
  "@context": [
    "https://www.w3.org/ns/activitystreams",
    "https://w3id.org/security/v1",
    "https://w3id.org/fep/7e9f"
  ],
  "type": "amic:SuggestionRequest",
  "personOfInterest": "https://mastodon.example/users/alice",
  "languages": ["ca", "en"],
  "subjects": ["rust", "elixir"],
  "excludeBlocked": true,
  "limit": 10
}
```

### Properties

| Term | Cardinality | Description |
|---|---|---|
| `amic:personOfInterest` | REQUIRED | `@id` of the actor to generate suggestions for. |
| `amic:languages` | OPTIONAL | Set of BCP 47 language tags. Suggestions whose actor posts in none of these languages SHOULD be excluded. An empty set means no language constraint. |
| `amic:subjects` | OPTIONAL | Set of subject terms. Suggestions are biased toward actors whose subject profile overlaps. An empty set means no subject constraint. |
| `amic:excludeBlocked` | OPTIONAL | Boolean, default `true`. When true, the aggregator SHOULD exclude actors the person of interest has blocked or muted, where that information is available to it. |
| `amic:limit` | OPTIONAL | Positive integer, default `10`, maximum `100`. |

`amic:languages` values MUST be BCP 47 tags as defined in [BCP-47]. A
`language` value that is not a valid tag MUST be ignored rather than causing the
request to fail.

`amic:subjects` values are free-form lowercase terms. An aggregator that does not
recognise a subject MUST ignore it rather than failing. This keeps the request
format stable as subject vocabularies evolve.

### Combination rules

The three criteria combine as **AND across criteria, OR within a criterion**:

- An actor is a candidate only if it satisfies **every** criterion that was
  supplied. Omitting a criterion removes it from the conjunction entirely.
- Within `amic:languages`, an actor matches if it posts in **any** of the listed
  languages.
- Within `amic:subjects`, an actor matches if its subject profile overlaps **any**
  of the listed subjects.

Formally, for a request with languages `L` and subjects `S`, an actor `a` is a
candidate iff:

```
(L = ∅  ∨  langs(a) ∩ L ≠ ∅)  ∧  (S = ∅  ∨  subjects(a) ∩ S ≠ ∅)
```

An empty or absent criterion is vacuously satisfied. An aggregator MUST NOT
interpret an empty list as "match nothing".

**Absence of a profile is not disinterest.** An actor with no subject profile at
all SHOULD be treated as satisfying the subject criterion, because a missing
profile is missing evidence rather than negative evidence. An actor with a
profile that misses every requested subject SHOULD be excluded.

An aggregator MAY additionally *rank* by subject overlap, but MUST NOT let
ranking override the filtering above: an actor that fails a supplied criterion
MUST NOT appear in the response, however high it would otherwise score.

### Delivering a request

A client submits a request by POSTing it to the aggregator's `inbox`, wrapped in
an ordinary `Create` activity, signed with HTTP Signatures as usual:

```json
{
  "@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/fep/7e9f"],
  "type": "Create",
  "actor": "https://mastodon.example/users/alice",
  "to": "https://amic.example/actor",
  "object": {
    "type": "amic:SuggestionRequest",
    "personOfInterest": "https://mastodon.example/users/alice",
    "languages": ["ca", "en"],
    "subjects": ["rust"],
    "limit": 10
  }
}
```

A client MAY instead send a `SuggestionRequest` to a query URL when the
aggregator advertises one via `amic:queryEndpoint` (for example via `POST` with
an `amic:SuggestionRequest` body). This is OPTIONAL; the inbox path is REQUIRED.
On `amic:queryEndpoint`, an aggregator MAY allow unauthenticated requests when
the `personOfInterest` is `discoverable: true`, and MUST require an HTTP
Signature from the `personOfInterest` when `discoverable: false`.

The aggregator MUST verify the HTTP Signature. It SHOULD reject a request whose
`personOfInterest` is not the signing actor, because generating suggestions for
a third party reveals information about that party's subscriptions. An aggregator
MAY allow third-party requests when the person of interest is marked
`discoverable: true` and the aggregator's policy permits it.


## The `amic:SuggestionCollection` response

The aggregator responds by delivering an `amic:SuggestionCollection` to the
requesting actor's inbox, wrapped in a signed `Create` activity (standard
ActivityPub server-to-server delivery). On an optional `amic:queryEndpoint`, the
`amic:SuggestionCollection` is returned directly as the HTTP response body.

```json
{
  "@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/fep/7e9f"],
  "id": "https://amic.example/suggestions/01J8XYZ",
  "type": "amic:SuggestionCollection",
  "attributedTo": "https://amic.example/actor",
  "personOfInterest": "https://mastodon.example/users/alice",
  "totalItems": 2,
  "orderedItems": [
    {
      "type": "amic:Suggestion",
      "suggestion": "https://fosstodon.example/users/bob",
      "confidence": 0.82,
      "reason": [
        "shares 14 subscriptions with you",
        "posts about rust, elixir"
      ]
    },
    {
      "type": "amic:Suggestion",
      "suggestion": "https://hachyderm.example/users/carol",
      "confidence": 0.61,
      "reason": ["follows 6 people you follow"]
    }
  ]
}
```

### Properties

| Term | Cardinality | Description |
|---|---|---|
| `amic:suggestion` | REQUIRED | `@id` of the suggested actor. |
| `amic:confidence` | REQUIRED | Number in `0.0..1.0`. Relative confidence, not a probability. |
| `amic:reason` | REQUIRED | Non-empty list of human-readable strings. |

`orderedItems` MUST be sorted by descending `confidence`.

`amic:reason` strings are for display to a human. They MUST NOT contain
information the person of interest could not already obtain from public
ActivityPub data. Implementations SHOULD phrase them in the second person
("shares subscriptions with you") so clients can render them directly.

An aggregator MUST NOT include in `orderedItems` any actor that:

- is the `personOfInterest` itself;
- the person of interest already subscribes to;
- has published an `amic:OptOut` (see below);
- is marked `discoverable: false`.

An aggregator SHOULD NOT return more than three suggestions from the same
instance, to avoid the result collapsing into "the local instance".

### Empty results

An aggregator that can produce no suggestions MUST still respond, with
`totalItems: 0` and an empty `orderedItems`. Silence is indistinguishable from
failure.


## The `amic:OptOut` mechanism

Any actor can be excluded from all suggestions by publishing an `amic:OptOut`
object and delivering it to an aggregator's inbox.

```json
{
  "@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/fep/7e9f"],
  "type": "Create",
  "actor": "https://mastodon.example/users/dave",
  "to": "https://amic.example/actor",
  "object": {
    "type": "amic:OptOut",
    "actor": "https://mastodon.example/users/dave"
  }
}
```

An aggregator that receives an `amic:OptOut` MUST:

1. verify the HTTP Signature, and reject the request unless the signing actor is
   the `actor` named in the object;
2. record the actor as opted out;
3. exclude that actor from all future suggestions, including suggestions
   generated for other people;
4. respond with `202 Accepted`.

An aggregator SHOULD also honour an `amic:optedOut: true` property on an actor
document, so an actor can opt out by editing their own profile without
contacting every aggregator individually.

Opting out MUST NOT require the actor to delete content, leave their instance, or
justify the decision. An aggregator MAY provide a way to reverse it, but MUST NOT
make reversal a precondition of honouring it.


## Privacy and politeness

This proposal deals with public data, but public data still warrants care.

- An aggregator MUST only use publicly addressable ActivityPub data. It MUST NOT
  use direct messages, followers-only posts, or any content not addressed to the
  public collection.
- An aggregator MUST honour `robots.txt` for any non-ActivityPub endpoint it
  fetches.
- An aggregator SHOULD limit itself to one request per second per host, and MUST
  identify itself in a `User-Agent` that includes a URL explaining the service
  and how to opt out.
- An aggregator MUST NOT store post bodies. Derived features (subject terms,
  language tags, content hashes) are sufficient for this proposal and are far
  less sensitive than retained text.
- An aggregator MUST NOT reveal, in a `reason` string, anything about a
  suggestion's subscriptions beyond what is publicly visible.

These are requirements on implementations, not on the protocol, but a FEP that
encourages crawling without them would do the Fediverse a disservice.


## Backwards compatibility

### Versioning

The namespace URI `https://w3id.org/fep/7e9f#` is **versionless and stable**.
Breaking changes are made by publishing a new FEP, not by revising this
namespace. Additive changes — new OPTIONAL properties — are made in place.

An aggregator MAY advertise the vocabulary revision it implements:

```json
{
  "@context": ["https://www.w3.org/ns/activitystreams", "https://w3id.org/fep/7e9f"],
  "id": "https://amic.example/actor",
  "type": "amic:Aggregator",
  "amic:vocabularyRevision": 1
}
```

A client that sees a `amic:vocabularyRevision` higher than it understands MUST
still send a request; unknown properties are ignored by definition.

### Unknown terms

Implementations MUST ignore unknown properties on requests and responses, and
MUST ignore unknown subject terms. This is what makes additive evolution safe.

### Existing software

An implementation that does not understand this FEP sees:

- an ordinary actor with an unfamiliar `type` value — ActivityPub software
  routinely encounters unknown actor types and treats them as generic actors;
- an ordinary `Create` activity containing an unfamiliar object type — which it
  will ignore;
- an ordinary `OrderedCollection`-shaped response.

No existing behaviour changes. No new endpoints are required. An aggregator that
is never contacted costs an unaware implementation nothing.


## Security considerations

**Third-party requests.** A request naming someone else as `personOfInterest`
could be used to infer that person's subscriptions by differencing results.
Aggregators SHOULD require the requester to be the person of interest, and MUST
require it unless the person of interest is `discoverable: true`.

**Enumeration.** An attacker could probe `amic:subjects` to learn an
aggregator's vocabulary, or vary requests to reconstruct its graph. Aggregators
SHOULD rate-limit per requester and MAY return coarsened results to unauthenticated
requesters.

**Opt-out spoofing.** An attacker could try to opt out someone else, removing
them from recommendations. This is why the signature check in the opt-out section
is a MUST: the signing actor must be the actor being opted out.

**Confidence is not truth.** `amic:confidence` is relative to the aggregator's
own model. Clients MUST NOT present it to users as a probability.


## Implementations

- [Amic](https://codeberg.org/amic/amic) — reference implementation in Elixir.


## References

- Christine Lemmer-Webber, Jessica Tallon, Erin Shepherd, Amy Guy, Evan
  Prodromou, [ActivityPub], 2018
- S. Bradner, [Key words for use in RFCs to Indicate Requirement Levels][RFC-2119], 1997
- A. Phillips, M. Davis, [Tags for Identifying Languages][BCP-47], 2009
- [FEP-a4ed: The Fediverse Enhancement Proposal Process][FEP-a4ed], 2021
- [FEP-f1d5: NodeInfo in Fediverse Software][FEP-f1d5], 2023

[ActivityPub]: https://www.w3.org/TR/activitypub/
[RFC-2119]: https://www.rfc-editor.org/rfc/rfc2119
[BCP-47]: https://www.rfc-editor.org/rfc/bcp/bcp47.txt
[FEP-a4ed]: https://codeberg.org/fediverse/fep/src/branch/main/fep/a4ed/fep-a4ed.md
[FEP-f1d5]: https://codeberg.org/fediverse/fep/src/branch/main/fep/f1d5/fep-f1d5.md


## Copyright

CC0 1.0 Universal (CC0 1.0) Public Domain Dedication

To the extent possible under law, the authors of this Fediverse Enhancement
Proposal have waived all copyright and related or neighboring rights to this
work.
