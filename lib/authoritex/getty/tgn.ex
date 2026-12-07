defmodule Authoritex.Getty.TGN do
  @desc "Getty Thesaurus of Geographic Names (TGN)"
  @moduledoc """
  Authoritex implementation for the #{@desc}

  The hint for a TGN place is its chain of preferred parents (e.g., "Cook, Illinois,
  United States"), omitting the continent, "World", and the top of the hierarchy.

  The chain is read with a single SPARQL query that returns every parent of every
  place in the chain. When a place has more than one parent, the SPARQL data only
  tells us which of them are the preferred parent of *some* place, not which is the
  preferred parent of *this* place. If that still leaves more than one candidate, the
  place's JSON-LD document (which classifies its preferred parent exactly) is fetched.
  """

  alias Authoritex.Getty.Base

  use Authoritex.Getty.Base,
    subauthority: "tgn",
    description: @desc,
    name: "Thesaurus of Geographic Names",
    scope: "?s a crm:E53_Place ."

  @preferred_parent "http://vocab.getty.edu/aat/300449152"
  @top "http://vocab.getty.edu/tgn/1000000"

  def fetch_hint(id, document) do
    id
    |> List.wrap()
    |> hints(%{id => preferred_parent(document)})
    |> Map.get(id)
  end

  def search_hints(ids), do: hints(ids, %{})

  defp hints([], _), do: %{}

  defp hints(ids, known) do
    case parents(ids) do
      {:ok, parents} ->
        {hints, _} =
          Enum.reduce(ids, {%{}, known}, fn id, {hints, known} ->
            {chain, known} = walk(id, parents, known, [])
            {Map.put(hints, id, to_hint(chain)), known}
          end)

        hints

      _ ->
        %{}
    end
  end

  defp to_hint(chain) do
    case chain |> Enum.drop(-2) |> Enum.join(", ") do
      "" -> nil
      hint -> hint
    end
  end

  # Returns a map of place URI => list of %{id:, label:, preferred?:} parents for
  # every place in the given places' ancestries
  defp parents(ids) do
    values = Enum.map_join(ids, " ", &"<#{&1}>")

    """
    SELECT DISTINCT ?c ?p ?label ?preferred WHERE {
      VALUES ?r { #{values} }
      ?r crm:P89_falls_within* ?c .
      ?c crm:P89_falls_within ?p .
      ?p rdfs:label ?label .
      BIND(EXISTS { ?p crm:P2_has_type <#{@preferred_parent}> } AS ?preferred)
    }
    """
    |> Base.sparql()
    |> case do
      {:ok, bindings} ->
        {:ok,
         Enum.group_by(
           bindings,
           & &1["c"],
           &%{id: &1["p"], label: &1["label"], preferred?: &1["preferred"] == "true"}
         )}

      other ->
        other
    end
  end

  defp walk(id, parents, known, acc) when length(acc) < 25 do
    case choose(id, Map.get(parents, id, []), known) do
      {nil, known} ->
        {Enum.reverse(acc), known}

      {%{id: @top}, known} ->
        {Enum.reverse(acc), known}

      {%{id: parent_id, label: label}, known} ->
        if Enum.member?(acc, label),
          do: {Enum.reverse(acc), known},
          else: walk(parent_id, parents, known, [label | acc])
    end
  end

  defp walk(_, _, known, acc), do: {Enum.reverse(acc), known}

  defp choose(_id, [], known), do: {nil, known}
  defp choose(_id, [parent], known), do: {parent, known}

  defp choose(id, candidates, known) do
    case Enum.filter(candidates, & &1.preferred?) do
      [parent] ->
        {parent, known}

      preferred ->
        {preferred_id, known} = lookup_preferred_parent(id, known)

        {Enum.find(candidates, &(&1.id == preferred_id)) || List.first(preferred) ||
           List.first(candidates), known}
    end
  end

  defp lookup_preferred_parent(id, known) do
    case Map.fetch(known, id) do
      {:ok, parent} ->
        {parent, known}

      :error ->
        parent =
          case Base.fetch_document(id) do
            {:ok, document} -> preferred_parent(document)
            _ -> nil
          end

        {parent, Map.put(known, id, parent)}
    end
  end

  defp preferred_parent(document) do
    document
    |> Map.get("part_of", [])
    |> Enum.find_value(fn parent ->
      if Base.classified_as?(parent, @preferred_parent), do: parent["id"]
    end)
  end
end
