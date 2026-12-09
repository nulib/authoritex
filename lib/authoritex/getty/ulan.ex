defmodule Authoritex.Getty.ULAN do
  @desc "Getty Union List of Artist Names (ULAN)"
  @moduledoc "Authoritex implementation for the #{@desc}"

  use Authoritex.Getty.Base,
    subauthority: "ulan",
    description: @desc,
    name: "Union List of Artist Names",
    scope: "{ ?s a crm:E21_Person } UNION { ?s a crm:E74_Group }"

  @preferred_biography "http://vocab.getty.edu/aat/300460396"

  @doc "Produces each record's preferred biography, which is its hint"
  def hint_pattern do
    """
    ?s crm:P67i_is_referred_to_by ?b .
    ?b crm:P2_has_type <#{@preferred_biography}> ;
       crm:P190_has_symbolic_content ?value .
    """
  end

  def hints(_ids, rows) do
    rows
    |> Enum.filter(&Map.has_key?(&1, "value"))
    |> Enum.group_by(& &1["s"], & &1["value"])
    |> Map.new(fn {id, [biography | _]} -> {id, biography} end)
  end
end
