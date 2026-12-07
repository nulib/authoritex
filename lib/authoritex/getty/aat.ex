defmodule Authoritex.Getty.AAT do
  @desc "Getty Art & Architecture Thesaurus (AAT)"
  @moduledoc "Authoritex implementation for the #{@desc}"

  # Concepts only (excluding facets, hierarchies, and guide terms)
  use Authoritex.Getty.Base,
    subauthority: "aat",
    description: @desc,
    name: "Art & Architecture Thesaurus",
    scope: "?s crm:P2_has_type <http://vocab.getty.edu/aat/300458857> ."
end
