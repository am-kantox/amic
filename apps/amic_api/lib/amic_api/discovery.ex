defmodule AmicApi.Discovery do
  @moduledoc """
  Fediverse server-level and actor-level capability discovery:

    * **NodeInfo 2.1** ([FEP-f1d5](https://w3id.org/fep/f1d5)) — served at
      `GET /.well-known/nodeinfo` and `GET /nodeinfo/2.1` with software metadata,
      usage counts, and Amic/FEP-7e9f links.
    * **FEP-844e Capability Discovery** ([FEP-844e](https://w3id.org/fep/844e)) —
      attached to the `amic:Aggregator` actor (`/actor`) and local `Person`
      actors (`/users/:username`) via a `generator` `Application` object with
      an `implements` set.
  """

  import Ecto.Query

  alias AmicApi.Router
  alias AmicApi.Web.Meta
  alias AmicStore.{LocalUser, LocalUserNote, Repo}

  @nodeinfo_schema_2_1 "http://nodeinfo.diaspora.software/ns/schema/2.1"
  @repository_url "https://codeberg.org/amic/amic"
  @fep_7e9f_url "https://w3id.org/fep/7e9f"
  @fep_844e_url "https://w3id.org/fep/844e"
  @fep_f1d5_url "https://w3id.org/fep/f1d5"
  @http_signatures_url "https://datatracker.ietf.org/doc/html/draft-cavage-http-signatures-12"

  @doc """
  The NodeInfo 2.1 schema URI used as the JRD link relation and response MIME profile.
  """
  @spec nodeinfo_schema_2_1() :: String.t()
  def nodeinfo_schema_2_1, do: @nodeinfo_schema_2_1

  @doc """
  Build the `/.well-known/nodeinfo` JRD discovery document.
  """
  @spec nodeinfo_links(keyword()) :: map()
  def nodeinfo_links(opts \\ []) do
    origin = Keyword.get_lazy(opts, :origin, &Meta.public_origin/0)

    %{
      "links" => [
        %{
          "rel" => @nodeinfo_schema_2_1,
          "href" => origin <> "/nodeinfo/2.1"
        }
      ]
    }
  end

  @doc """
  Build the NodeInfo 2.1 payload (`/nodeinfo/2.1`).
  """
  @spec nodeinfo_2_1(keyword()) :: map()
  def nodeinfo_2_1(opts \\ []) do
    origin = Keyword.get_lazy(opts, :origin, &Meta.public_origin/0)
    aggregator_id = Keyword.get_lazy(opts, :aggregator_id, &Router.aggregator_id/0)
    usage = Keyword.get_lazy(opts, :usage, &compute_usage/0)

    %{
      "version" => "2.1",
      "software" => %{
        "name" => "amic",
        "version" => software_version(),
        "repository" => @repository_url,
        "homepage" => @repository_url
      },
      "protocols" => ["activitypub"],
      "services" => %{
        "inbound" => [],
        "outbound" => []
      },
      "openRegistrations" => false,
      "usage" => usage,
      "metadata" => %{
        "nodeName" => "Amic",
        "nodeDescription" => "Federated subscription suggestions (FEP-7e9f).",
        "aggregator" => aggregator_id,
        "queryEndpoint" => origin <> "/v1/suggestions",
        "openapi" => origin <> "/openapi.json",
        "swagger" => origin <> "/swagger",
        "fep" => [@fep_7e9f_url, @fep_844e_url, @fep_f1d5_url],
        "vocabularyRevision" => 1
      }
    }
  end

  @doc """
  Inline JSON-LD `@context` definition for FEP-844e's `implements` term.
  """
  @spec fep_844e_context() :: map()
  def fep_844e_context do
    %{
      "implements" => %{
        "@id" => "https://w3id.org/fep/844e/implements",
        "@type" => "@id",
        "@container" => "@set"
      }
    }
  end

  @doc """
  FEP-844e `generator` (`Application`) object advertising the specifications
  implemented by this Amic node.
  """
  @spec fep_844e_generator() :: map()
  def fep_844e_generator do
    %{
      "type" => "Application",
      "name" => "Amic",
      "url" => @repository_url,
      "implements" => [
        %{
          "href" => @fep_7e9f_url,
          "name" => "FEP-7e9f: Federated subscription suggestions"
        },
        %{
          "href" => @fep_844e_url,
          "name" => "FEP-844e: Capability discovery"
        },
        %{
          "href" => @fep_f1d5_url,
          "name" => "FEP-f1d5: NodeInfo in Fediverse Software"
        },
        %{
          "href" => @http_signatures_url,
          "name" => "HTTP Signatures (draft-cavage-http-signatures-12)"
        }
      ]
    }
  end

  @doc """
  Return the running `:amic_api` application version string.
  """
  @spec software_version() :: String.t()
  def software_version do
    case Application.spec(:amic_api, :vsn) do
      nil -> "0.1.0"
      vsn -> to_string(vsn)
    end
  end

  defp compute_usage do
    active_users = safe_count(from(u in LocalUser, where: u.status == "active"))
    local_posts = safe_count(from(n in LocalUserNote))

    %{
      "users" => %{
        "total" => active_users,
        "activeHalfyear" => active_users,
        "activeMonth" => active_users
      },
      "localPosts" => local_posts
    }
  end

  defp safe_count(query) do
    Repo.aggregate(query, :count, :id)
  rescue
    _ -> 0
  catch
    :exit, _ -> 0
  end
end
