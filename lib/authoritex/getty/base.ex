defmodule Authoritex.Getty.Base do
  @moduledoc """
  Abstract Authoritex implementation for Getty authorities & vocabularies

  The Getty Vocabularies are published as [Linked Art](https://linked.art/model/)
  JSON-LD documents, with a SPARQL endpoint at `https://data.getty.edu/vocab/sparql`
  (see the [documentation](https://data.getty.edu/vocabularies/docs/)).

  * `fetch/1` reads the record's preferred label, all of its names, and its hint
    data with a single SPARQL query.
  * `search/2` uses the [Getty Vocabularies Reconciliation
    Service](https://services.getty.edu/vocab/reconcile/) (which matches preferred and
    alternate names, word by word), then reads the hint data for all of the results
    with a single SPARQL query. The SPARQL endpoint has no full-text
    index, so it can't be used for keyword search.

  ## Options for `use Authoritex.Getty.Base`

  * `:subauthority` -- the vocabulary's path segment (e.g., `"aat"`), which is also
    its reconciliation service type (e.g., `"/aat"`)
  * `:code` -- the authority's short code (default: the subauthority)
  * `:description` -- the authority's description
  * `:name` -- the vocabulary's name, used as the hint by `Authoritex.Getty`

  ## Hints

  Implementing modules can override two functions to provide hints:

  * `hint_pattern/0` returns a SPARQL graph pattern (or `nil`) that, given a bound
    `?s`, produces the rows needed to build `?s`'s hint. It may bind any of `?c`,
    `?p`, `?value`, and `?preferred`.
  * `hints/2` is given a list of URIs and the rows (as maps of variable name to
    value, including `"s"`) for those URIs, and returns a map of URI => hint.
  """

  alias Authoritex.HTTP.Client, as: HttpClient

  @sparql_endpoint "https://data.getty.edu/vocab/sparql"
  @reconciliation_endpoint "https://services.getty.edu/vocab/reconcile/"

  @getty_uri ~r/^http:\/\/vocab\.getty\.edu\/[a-z]+\/[^\s<>"{}|\\^`]+$/

  @sparql_prefixes """
  PREFIX crm: <http://www.cidoc-crm.org/cidoc-crm/>
  PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#>
  """

  defmacro __using__(use_opts) do
    quote bind_quoted: [
            subauthority: use_opts[:subauthority],
            code: use_opts[:code] || use_opts[:subauthority],
            description: use_opts[:description],
            name: use_opts[:name] || use_opts[:description]
          ] do
      use Authoritex

      @http_uri "http://vocab.getty.edu/#{subauthority}/"
      @prefix "#{subauthority}:"
      @vocabulary_name name

      @normalize_prefixes [
        "http://vocab.getty.edu/#{subauthority}/",
        "https://vocab.getty.edu/#{subauthority}/",
        "https://data.getty.edu/vocab/#{subauthority}/",
        "https://www.getty.edu/research/vocabularies/#{subauthority}/"
      ]

      @impl Authoritex
      def can_resolve?(@http_uri <> _id), do: true
      def can_resolve?(@prefix <> _id), do: true
      def can_resolve?(_), do: false

      @impl Authoritex
      def code, do: unquote(code)

      @impl Authoritex
      def description, do: unquote(description)

      @doc "The vocabulary's name"
      def vocabulary_name, do: @vocabulary_name

      @doc "The vocabulary's type in the Getty Vocabularies Reconciliation Service"
      def reconciliation_type, do: "/#{unquote(subauthority)}"

      @impl Authoritex
      def fetch(@prefix <> id), do: fetch(@http_uri <> id)
      def fetch(id), do: Authoritex.Getty.Base.fetch(id, __MODULE__)

      @impl Authoritex
      def normalize(@prefix <> id) when id != "", do: @http_uri <> id

      def normalize(id) when is_binary(id) do
        Enum.find_value(@normalize_prefixes, fn prefix ->
          if String.starts_with?(id, prefix) and id != prefix,
            do: String.replace_prefix(id, prefix, @http_uri),
            else: nil
        end)
      end

      def normalize(_), do: nil

      @impl Authoritex
      def search(query, max_results \\ 30) do
        with {:ok, results} <-
               Authoritex.Getty.Base.find(query, max_results, reconciliation_type()) do
          hints = results |> Enum.map(& &1.id) |> Authoritex.Getty.Base.hints(__MODULE__)

          {:ok, Enum.map(results, &Map.put(&1, :hint, Map.get(hints, &1.id)))}
          |> Authoritex.search_results()
        end
      end

      @doc "A SPARQL graph pattern producing the hint rows for `?s` (see `Authoritex.Getty.Base`)"
      def hint_pattern, do: nil

      @doc "Builds a map of URI => hint from the hint rows for a list of URIs"
      def hints(_ids, _rows), do: %{}

      defoverridable hint_pattern: 0, hints: 2
    end
  end

  @doc """
  Fetches a record with a single SPARQL query (including the rows produced by
  `module`'s `hint_pattern/0`) and turns it into an `Authoritex.Record`.
  """
  def fetch(id, module) do
    with {:ok, %{label: label, names: names, hint_rows: rows}} <- fetch_data(id, module) do
      hint = [id] |> module.hints(rows) |> Map.get(id)

      {:ok,
       %{
         id: id,
         label: label,
         qualified_label: qualify(label, hint),
         hint: hint,
         variants: names |> Enum.reject(&(&1 == label)) |> Enum.uniq() |> Enum.sort(),
         related: []
       }}
      |> Authoritex.fetch_result()
    end
  end

  defp fetch_data(id, module) do
    if Regex.match?(@getty_uri, id) do
      """
      SELECT ?kind ?s ?c ?p ?value ?preferred WHERE {
        VALUES ?s { <#{id}> }
        {
          ?s rdfs:label ?value .
          BIND("label" AS ?kind)
        } UNION {
          ?s crm:P1_is_identified_by ?n .
          ?n a crm:E33_E41_Linguistic_Appellation ;
             crm:P190_has_symbolic_content ?value .
          BIND("name" AS ?kind)
        }#{hint_union(module.hint_pattern())}
      }
      """
      |> sparql()
      |> to_data()
    else
      {:error, 404}
    end
  end

  defp hint_union(nil), do: ""
  defp hint_union(pattern), do: ~s| UNION {\n#{pattern}\nBIND("hint" AS ?kind)\n}|

  defp to_data({:ok, rows}) do
    case Enum.find(rows, &(&1["kind"] == "label")) do
      nil ->
        {:error, 404}

      %{"value" => label} ->
        {:ok,
         %{
           label: label,
           names: for(%{"kind" => "name", "value" => name} <- rows, do: name),
           hint_rows: Enum.reject(rows, &(&1["kind"] in ["label", "name"]))
         }}
    end
  end

  defp to_data(other), do: other

  @doc """
  Reads the hint data for a list of URIs (search results) with a single SPARQL query
  and builds their hints with `module`'s `hints/2`. Returns an empty map if there's
  no hint pattern or the query fails, so a search doesn't fail for want of hints.
  """
  def hints(ids, module) do
    with pattern when is_binary(pattern) <- module.hint_pattern(),
         [_ | _] = ids <- Enum.filter(ids, &Regex.match?(@getty_uri, &1)),
         {:ok, rows} <-
           sparql("""
           SELECT ?s ?c ?p ?value ?preferred WHERE {
             VALUES ?s { #{Enum.map_join(ids, " ", &"<#{&1}>")} }
           #{pattern}
           }
           """) do
      module.hints(ids, rows)
    else
      _ -> %{}
    end
  end

  @doc """
  Fetches and decodes the JSON-LD document for a Getty URI (requested directly from
  `data.getty.edu` to avoid the redirects from `vocab.getty.edu`)
  """
  def fetch_document(id) do
    id
    |> String.replace_prefix("http://vocab.getty.edu/", "https://data.getty.edu/vocab/")
    |> HttpClient.get(headers: [{"accept", "application/ld+json"}])
    |> case do
      {:ok, %{status: 200, body: body}} ->
        case decode(body) do
          {:ok, %{"_label" => label} = document} when is_binary(label) -> {:ok, document}
          _ -> {:error, {:bad_response, body}}
        end

      {:ok, %{status: status}} ->
        {:error, status}

      {:error, error} ->
        {:error, error}
    end
  end

  defp qualify(label, nil), do: label
  defp qualify(label, ""), do: label
  defp qualify(label, hint), do: "#{label} (#{hint})"

  @doc "Returns true if the Linked Art node is classified as the given AAT type"
  def classified_as?(node, type) do
    node
    |> Map.get("classified_as", [])
    |> Enum.any?(&(&1["id"] == type))
  end

  @doc """
  Finds up to `max_results` records (as `%{id:, label:}` maps) matching `query`
  using the Getty Vocabularies Reconciliation Service. `type` is the service's
  type for a vocabulary (e.g., `"/aat"`), or `"/all"` to search all vocabularies.

  Results are ordered with exact (case-insensitive) label matches first, then
  labels starting with the query, then the rest, each in the service's score order.
  """
  def find(query, max_results, type) do
    case String.trim(query) do
      "" ->
        {:ok, []}

      query ->
        %{"q0" => %{"query" => query, "type" => type, "limit" => max_results}}
        |> reconcile()
        |> case do
          {:ok, results} -> {:ok, rank(results, query, max_results)}
          other -> other
        end
    end
  end

  # The service usually responds in well under a second, but requests occasionally
  # stall; a short receive timeout lets Req's retry kick in sooner
  defp reconcile(queries) do
    case HttpClient.get(@reconciliation_endpoint,
           params: [queries: Jason.encode!(queries)],
           receive_timeout: 5_000
         ) do
      {:ok, %{status: 200, body: body}} ->
        case decode(body) do
          {:ok, %{"q0" => %{"result" => results}}} when is_list(results) ->
            {:ok,
             Enum.map(results, fn result ->
               %{
                 id: "http://vocab.getty.edu/" <> result["id"],
                 label: result["name"],
                 score: result["score"] || 0
               }
             end)}

          _ ->
            {:error, {:bad_response, body}}
        end

      {:ok, %{status: status}} ->
        {:error, status}

      {:error, error} ->
        {:error, error}
    end
  end

  defp rank(results, query, max_results) do
    q = String.downcase(query)

    results
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(fn %{label: label, score: score} ->
      l = String.downcase(label)

      cond do
        l == q -> {0, -score}
        String.starts_with?(l, q) -> {1, -score}
        true -> {2, -score}
      end
    end)
    |> Enum.take(max_results)
    |> Enum.map(&Map.take(&1, [:id, :label]))
  end

  @doc """
  Runs a SPARQL query against the Getty endpoint, returning a list of bindings
  (maps of variable name to value).
  """
  def sparql(query, opts \\ []) do
    query =
      (@sparql_prefixes <> query)
      |> String.trim()

    @sparql_endpoint
    |> HttpClient.get(
      Keyword.merge(
        [headers: [{"accept", "application/sparql-results+json"}], params: [query: query]],
        opts
      )
    )
    |> parse_sparql_result()
  end

  defp parse_sparql_result({:ok, %{status: 200, body: body}}) do
    case decode(body) do
      {:ok, %{"results" => %{"bindings" => bindings}}} ->
        {:ok,
         Enum.map(bindings, fn binding ->
           Map.new(binding, fn {var, %{"value" => value}} -> {var, value} end)
         end)}

      _ ->
        {:error, {:bad_response, body}}
    end
  end

  defp parse_sparql_result({:ok, %{status: status}}), do: {:error, status}
  defp parse_sparql_result({:error, error}), do: {:error, error}

  defp decode(body) when is_map(body), do: {:ok, body}

  defp decode(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
      _ -> :error
    end
  end

  defp decode(_), do: :error
end
