defmodule Authoritex.Getty.TGNTest do
  alias Authoritex.Getty.TGN

  use Authoritex.TestCase,
    module: TGN,
    code: "tgn",
    description: "Getty Thesaurus of Geographic Names (TGN)",
    test_uris: [
      "http://vocab.getty.edu/tgn/2236134",
      "tgn:2236134"
    ],
    bad_uri: "http://vocab.getty.edu/tgn/wrong-id",
    expected: [
      id: "http://vocab.getty.edu/tgn/2236134",
      label: "Chicago River",
      qualified_label: "Chicago River (Cook, Illinois, United States)",
      hint: "Cook, Illinois, United States",
      variants: []
    ],
    normalize_uris: [
      "http://vocab.getty.edu/tgn/2236134",
      "https://vocab.getty.edu/tgn/2236134",
      "https://www.getty.edu/research/vocabularies/tgn/2236134",
      "https://data.getty.edu/vocab/tgn/2236134"
    ],
    search_result_term: "chicago river",
    search_count_term: "chicago"

  describe "hints/2" do
    defp parent(child, parent, label, preferred \\ true) do
      %{
        "s" => "tgn:place",
        "c" => child,
        "p" => parent,
        "value" => label,
        "preferred" => to_string(preferred)
      }
    end

    test "builds the chain of preferred parents, dropping the continent and World" do
      rows = [
        parent("tgn:place", "tgn:county", "County"),
        parent("tgn:county", "tgn:state", "State"),
        parent("tgn:state", "tgn:nation", "Nation"),
        parent("tgn:nation", "tgn:continent", "Continent"),
        parent("tgn:nation", "tgn:alliance", "Trade Alliance", false),
        parent("tgn:alliance", "tgn:continent", "Continent"),
        parent("tgn:continent", "tgn:world", "World"),
        parent("tgn:world", "http://vocab.getty.edu/tgn/1000000", "Top of the TGN hierarchy")
      ]

      assert TGN.hints(["tgn:place"], rows) == %{"tgn:place" => "County, State, Nation"}
    end

    test "a place with no parents below the continent has no hint" do
      rows = [
        parent("tgn:place", "tgn:world", "World"),
        parent("tgn:world", "http://vocab.getty.edu/tgn/1000000", "Top of the TGN hierarchy")
      ]

      assert TGN.hints(["tgn:place"], rows) == %{"tgn:place" => nil}
    end
  end
end
