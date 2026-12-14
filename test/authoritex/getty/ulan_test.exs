defmodule Authoritex.Getty.ULANTest do
  alias Authoritex.Getty.ULAN

  use Authoritex.TestCase,
    module: ULAN,
    code: "ulan",
    description: "Getty Union List of Artist Names (ULAN)",
    test_uris: [
      "http://vocab.getty.edu/ulan/500447664",
      "ulan:500447664"
    ],
    bad_uri: "http://vocab.getty.edu/ulan/wrong-id",
    expected: [
      id: "http://vocab.getty.edu/ulan/500447664",
      label: "Palmer, Potter",
      qualified_label: "Palmer, Potter (American businessman, 1826-1902)",
      hint: "American businessman, 1826-1902",
      variants: ["Potter Palmer"]
    ],
    normalize_uris: [
      "http://vocab.getty.edu/ulan/500447664",
      "https://vocab.getty.edu/ulan/500447664",
      "https://www.getty.edu/research/vocabularies/ulan/500447664",
      "https://data.getty.edu/vocab/ulan/500447664",
      "ulan:500447664"
    ],
    search_result_term: "potter palmer",
    search_count_term: "palmer"

  describe "retired records" do
    test "are no longer published" do
      use_cassette "ulan_retired_record", match_requests_on: [:query] do
        assert ULAN.fetch("http://vocab.getty.edu/ulan/500461126") == {:error, 404}
      end
    end
  end

  test "hints/2 uses each record's preferred biography" do
    rows = [
      %{"s" => "ulan:1", "value" => "Painter, 1900-1950"},
      %{"s" => "ulan:2", "value" => "Sculptor, born 1960"}
    ]

    assert ULAN.hints(["ulan:1", "ulan:2", "ulan:3"], rows) == %{
             "ulan:1" => "Painter, 1900-1950",
             "ulan:2" => "Sculptor, born 1960"
           }
  end
end
