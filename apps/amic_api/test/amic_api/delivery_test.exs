defmodule AmicApi.DeliveryTest do
  @moduledoc """
  Tests for delivering a suggestion collection to a requester's inbox.

  Delivery is optional in the spec, so the important property is that a failure
  never breaks the request.
  """
  use ExUnit.Case, async: true

  alias AmicActivitypub.Client
  alias AmicApi.Delivery

  @alice "https://a.example/alice"
  @collection %{"type" => "amic:SuggestionCollection", "totalItems" => 0}

  defp actor_with_inbox(inbox) do
    fn _actor_id ->
      {:ok, Client.normalise_actor(%{"id" => @alice, "inbox" => inbox})}
    end
  end

  defp actor_without_inbox do
    fn _actor_id -> {:ok, Client.normalise_actor(%{"id" => @alice})} end
  end

  defp ok_client do
    fn _url, _headers, _body -> {:ok, 202} end
  end

  describe "deliver/3" do
    test "posts the collection wrapped in a Create activity with matching Digest to the actor's inbox" do
      parent = self()

      client = fn url, headers, raw_body ->
        send(parent, {:posted, url, headers, raw_body})
        {:ok, 202}
      end

      assert :ok =
               Delivery.deliver(@alice, @collection,
                 actor_fetcher: actor_with_inbox("https://a.example/inbox"),
                 http_client: client
               )

      assert_received {:posted, "https://a.example/inbox", headers, raw_body}
      assert headers["digest"] == AmicActivitypub.Signature.digest(raw_body)
      decoded = Jason.decode!(raw_body)
      assert decoded["type"] == "Create"
      assert decoded["object"] == @collection
    end

    test "returns an error when the actor has no inbox" do
      assert {:error, :no_inbox} =
               Delivery.deliver(@alice, @collection,
                 actor_fetcher: actor_without_inbox(),
                 http_client: ok_client()
               )
    end

    test "returns an error when the actor cannot be fetched" do
      failing = fn _actor_id -> {:error, {:http_status, 404}} end

      assert {:error, {:actor_fetch_failed, {:http_status, 404}}} =
               Delivery.deliver(@alice, @collection,
                 actor_fetcher: failing,
                 http_client: ok_client()
               )
    end

    test "returns an error on a non-2xx response" do
      client = fn _url, _headers, _body -> {:ok, 500} end

      assert {:error, {:delivery_failed, 500}} =
               Delivery.deliver(@alice, @collection,
                 actor_fetcher: actor_with_inbox("https://a.example/inbox"),
                 http_client: client
               )
    end

    test "returns an error on transport failure" do
      client = fn _url, _headers, _body -> {:error, :timeout} end

      assert {:error, {:delivery_failed, :timeout}} =
               Delivery.deliver(@alice, @collection,
                 actor_fetcher: actor_with_inbox("https://a.example/inbox"),
                 http_client: client
               )
    end
  end

  describe "signing" do
    test "signs the delivery when a private key is supplied" do
      {private_pem, _public} = AmicActivitypub.Signature.generate_keypair()
      parent = self()

      client = fn _url, headers, _body ->
        send(parent, {:headers, headers})
        {:ok, 202}
      end

      assert :ok =
               Delivery.deliver(@alice, @collection,
                 actor_fetcher: actor_with_inbox("https://a.example/inbox"),
                 http_client: client,
                 private_key: private_pem,
                 key_id: "https://amic.example/actor#main-key"
               )

      assert_received {:headers, headers}
      assert Map.has_key?(headers, "signature")
      assert headers["signature"] =~ "keyId=\"https://amic.example/actor#main-key\""
    end

    test "delivers unsigned when no key is configured" do
      parent = self()

      client = fn _url, headers, _body ->
        send(parent, {:headers, headers})
        {:ok, 202}
      end

      assert :ok =
               Delivery.deliver(@alice, @collection,
                 actor_fetcher: actor_with_inbox("https://a.example/inbox"),
                 http_client: client
               )

      assert_received {:headers, headers}
      refute Map.has_key?(headers, "signature")
    end

    test "always identifies itself in the User-Agent" do
      parent = self()

      client = fn _url, headers, _body ->
        send(parent, {:headers, headers})
        {:ok, 202}
      end

      :ok =
        Delivery.deliver(@alice, @collection,
          actor_fetcher: actor_with_inbox("https://a.example/inbox"),
          http_client: client
        )

      assert_received {:headers, headers}
      assert headers["user-agent"] =~ "Amic"
    end
  end
end
