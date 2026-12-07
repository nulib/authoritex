defmodule Authoritex.Getty.ULAN do
  @desc "Getty Union List of Artist Names (ULAN)"
  @moduledoc "Authoritex implementation for the #{@desc}"

  alias Authoritex.Getty.Base

  use Authoritex.Getty.Base,
    subauthority: "ulan",
    description: @desc,
    name: "Union List of Artist Names",
    scope: "{ ?s a crm:E21_Person } UNION { ?s a crm:E74_Group }"

  @preferred_biography "http://vocab.getty.edu/aat/300460396"

  @doc "The hint for a ULAN record is its preferred biography"
  def fetch_hint(_id, document) do
    document
    |> Map.get("referred_to_by", [])
    |> Enum.find_value(fn statement ->
      if Base.classified_as?(statement, @preferred_biography), do: statement["content"]
    end)
  end

  def search_hints([]), do: %{}

  def search_hints(ids) do
    values = Enum.map_join(ids, " ", &"<#{&1}>")

    """
    SELECT ?s ?bio WHERE {
      VALUES ?s { #{values} }
      ?s crm:P67i_is_referred_to_by ?b .
      ?b crm:P2_has_type <#{@preferred_biography}> ;
         crm:P190_has_symbolic_content ?bio .
    }
    """
    |> Base.sparql()
    |> case do
      {:ok, bindings} -> Map.new(bindings, &{&1["s"], &1["bio"]})
      _ -> %{}
    end
  end
end
