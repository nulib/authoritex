defmodule AuthoritexTest do
  use ExUnit.Case, async: false
  use ExVCR.Mock, adapter: ExVCR.Adapter.Finch
  alias Authoritex.{Record, SearchResult}

  doctest Authoritex, only: [normalize: 1]

  defmodule LegacyAuthority do
    @behaviour Authoritex
    def can_resolve?(_), do: true
    def code, do: "legacy"
    def description, do: "Legacy authority without normalize/1"
    def fetch(_), do: {:error, 404}
    def search(_, _), do: {:ok, []}
  end

  describe "normalize/1" do
    test "rejects strings that merely resemble an identifier" do
      for junk <- ["fsomething", "fst", "12345", "ulan:", "https://example.com/ulan/1"] do
        assert Authoritex.normalize(junk) == nil, "expected nil for #{inspect(junk)}"
      end
    end

    test "skips configured authorities that don't implement normalize/1" do
      original = Application.get_env(:authoritex, :authorities)
      Application.put_env(:authoritex, :authorities, [LegacyAuthority | original])
      on_exit(fn -> Application.put_env(:authoritex, :authorities, original) end)

      assert Authoritex.normalize("ulan:500447664") == "http://vocab.getty.edu/ulan/500447664"
    end
  end

  describe "authorities/0" do
    test "authorities configured" do
      assert Authoritex.authorities() |> length() > 0

      with expected_functions <- Authoritex.behaviour_info(:callbacks) do
        Authoritex.authorities()
        |> Enum.each(fn {mod, _, _} ->
          assert expected_functions -- mod.__info__(:functions) == []
        end)
      end
    end
  end

  describe "fetch/1" do
    test "success" do
      use_cassette "authoritex_fetch_success", match_requests_on: [:query] do
        expected = %Record{
          hint: nil,
          id: "http://id.loc.gov/authorities/names/no2011087251",
          label: "Valim, Jose",
          qualified_label: "Valim, Jose",
          variants: []
        }

        assert Authoritex.fetch("http://id.loc.gov/authorities/names/no2011087251") ==
                 {:ok, expected}

        assert Authoritex.fetch("info:lc/authorities/names/no2011087251") == {:ok, expected}
      end
    end

    test "failure" do
      use_cassette "authoritex_fetch_failure", match_requests_on: [:query] do
        assert Authoritex.fetch("http://id.loc.gov/authorities/names/wrong-id") ==
                 {:error, 404}
      end
    end

    test "unknown authority" do
      assert Authoritex.fetch("info:fake/no-authority/12345") ==
               {:error, :unknown_authority}
    end

    test "bad uri" do
      assert Authoritex.fetch(":http://id.loc.gov/authorities/names/no2009131449") ==
               {:error, :unknown_authority}
    end

    test "do not automatically redirect" do
      use_cassette "authoritex_fetch_no_redirect", match_requests_on: [:query] do
        assert {:ok,
                %Authoritex.Record{
                  id: "http://id.loc.gov/authorities/subjects/sh87003768",
                  label: "Gaṇeśa (Hindu deity)",
                  qualified_label: "Gaṇeśa (Hindu deity)",
                  hint: nil,
                  variants: _,
                  related: [replaced_by: "http://id.loc.gov/authorities/names/n2017065815"]
                }} = Authoritex.fetch("http://id.loc.gov/authorities/subjects/sh87003768")
      end
    end

    test "redirects on request" do
      use_cassette "authoritex_fetch_redirect", match_requests_on: [:query] do
        assert {:ok,
                %Authoritex.Record{
                  id: "http://id.loc.gov/authorities/names/n2017065815",
                  label: "Gaṇeśa (Hindu deity)",
                  qualified_label: "Gaṇeśa (Hindu deity)",
                  hint: nil,
                  variants: _,
                  related: [replaces: "http://id.loc.gov/authorities/subjects/sh87003768"]
                }} =
                 Authoritex.fetch("http://id.loc.gov/authorities/subjects/sh87003768",
                   redirect: true
                 )
      end
    end
  end

  describe "search/2" do
    test "result count" do
      use_cassette "authoritex_search_count", match_requests_on: [:query] do
        with {:ok, results} <- Authoritex.search("lcnaf", "smith") do
          assert length(results) == 30
        end

        with {:ok, results} <- Authoritex.search("lcnaf", "smith", 50) do
          assert length(results) == 50
        end
      end
    end

    test "expected result" do
      use_cassette "authoritex_search_results", match_requests_on: [:query] do
        with {:ok, results} <- Authoritex.search("lcnaf", "valim") do
          assert Enum.member?(results, %SearchResult{
                   id: "http://id.loc.gov/authorities/names/no2011087251",
                   label: "Valim, Jose",
                   hint: nil
                 })
        end
      end
    end

    test "no results" do
      use_cassette "authoritex_search_results_empty", match_requests_on: [:query] do
        assert {:ok, []} = Authoritex.search("lcnaf", "NO_resulteeeees")
      end
    end

    test "missing authority" do
      authority_code = "wrong"

      assert {:error, "Unknown authority: #{authority_code}"} ==
               Authoritex.search(authority_code, "term")

      assert {:error, "Unknown authority: #{authority_code}"} ==
               Authoritex.search(authority_code, "term", 3)
    end
  end

  describe "Jason.Encoder implementation" do
    test "Authoritex.SearchResult" do
      use_cassette "authoritex_search_results", match_requests_on: [:query] do
        with {:ok, results} <- Authoritex.search("lcnaf", "valim"),
             {:ok, json} <- Jason.encode(results) do
          assert String.contains?(
                   json,
                   ~s("id":"http://id.loc.gov/authorities/names/no2011087251")
                 )

          assert String.contains?(json, ~s("label":"Valim, Jose"))
        end
      end
    end

    test "Authoritex.Record" do
      use_cassette "authoritex_fetch_success", match_requests_on: [:query] do
        with {:ok, record} <-
               Authoritex.fetch("http://id.loc.gov/authorities/names/no2011087251"),
             {:ok, json} <- Jason.encode(record) do
          assert String.contains?(
                   json,
                   ~s("id":"http://id.loc.gov/authorities/names/no2011087251")
                 )

          assert String.contains?(json, ~s("label":"Valim, Jose"))
          assert String.contains?(json, ~s("qualified_label":"Valim, Jose"))
        end
      end
    end
  end

  if Version.match?(System.version(), ">= 1.18.0") do
    describe "JSON.Encoder implementation" do
      test "Authoritex.SearchResult" do
        use_cassette "authoritex_search_results", match_requests_on: [:query] do
          with {:ok, results} <- Authoritex.search("lcnaf", "valim"),
               json <- Jason.encode!(results) do
            assert String.contains?(
                     json,
                     ~s("id":"http://id.loc.gov/authorities/names/no2011087251")
                   )

            assert String.contains?(json, ~s("label":"Valim, Jose"))
          end
        end
      end

      test "Authoritex.Record" do
        use_cassette "authoritex_fetch_success", match_requests_on: [:query] do
          with {:ok, record} <-
                 Authoritex.fetch("http://id.loc.gov/authorities/names/no2011087251"),
               json <- Jason.encode!(record) do
            assert String.contains?(
                     json,
                     ~s("id":"http://id.loc.gov/authorities/names/no2011087251")
                   )

            assert String.contains?(json, ~s("label":"Valim, Jose"))
            assert String.contains?(json, ~s("qualified_label":"Valim, Jose"))
          end
        end
      end
    end
  end
end
