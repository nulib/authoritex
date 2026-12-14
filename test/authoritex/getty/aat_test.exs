defmodule Authoritex.Getty.AATTest do
  alias Authoritex.Getty.AAT

  use Authoritex.TestCase,
    module: AAT,
    code: "aat",
    description: "Getty Art & Architecture Thesaurus (AAT)",
    test_uris: [
      "http://vocab.getty.edu/aat/300265149",
      "aat:300265149"
    ],
    bad_uri: "http://vocab.getty.edu/aat/wrong-id",
    expected: [
      id: "http://vocab.getty.edu/aat/300265149",
      label: "dollars (paper money)",
      qualified_label: "dollars (paper money)",
      hint: nil,
      variants: [
        "Dollar",
        "Dollars",
        "dollar (paper money)",
        "dollar bill",
        "dollar bills",
        "dollars (papiergeld)",
        "mei yuan",
        "mei yüan",
        "měi yuán",
        "美元"
      ]
    ],
    normalize_uris: [
      "http://vocab.getty.edu/aat/300265149",
      "https://vocab.getty.edu/aat/300265149",
      "https://www.getty.edu/research/vocabularies/aat/300265149",
      "https://data.getty.edu/vocab/aat/300265149"
    ],
    search_result_term: "dollars",
    search_count_term: "paint"
end
