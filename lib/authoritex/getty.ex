defmodule Authoritex.Getty do
  @desc "Getty Vocabularies"
  @moduledoc """
  Authoritex implementation for the #{@desc}

  Searches across the AAT, TGN, and ULAN (using the vocabulary's name as each
  result's hint) and delegates fetches to the appropriate vocabulary's module.
  """

  use Authoritex

  alias Authoritex.Getty.{AAT, Base, TGN, ULAN}

  @subauthorities [AAT, TGN, ULAN]

  @impl Authoritex
  def can_resolve?(id), do: not is_nil(subauthority_for(id))

  @impl Authoritex
  def code, do: "getty"

  @impl Authoritex
  def description, do: @desc

  @impl Authoritex
  def fetch(id) do
    case subauthority_for(id) do
      nil -> {:error, "Cannot determine subauthority for #{id}"}
      mod -> mod.fetch(id)
    end
  end

  @impl Authoritex
  def normalize(id) do
    Enum.find_value(@subauthorities, & &1.normalize(id))
  end

  @impl Authoritex
  def search(query, max_results \\ 30) do
    with {:ok, results} <- Base.find(query, max_results, "/all") do
      {:ok, Enum.map(results, &Map.put(&1, :hint, vocabulary_name(&1.id)))}
      |> Authoritex.search_results()
    end
  end

  defp vocabulary_name(id) do
    case subauthority_for(id) do
      nil -> nil
      mod -> mod.vocabulary_name()
    end
  end

  defp subauthority_for(id), do: Enum.find(@subauthorities, & &1.can_resolve?(id))
end
