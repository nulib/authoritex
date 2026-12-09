defmodule Authoritex.Getty.Base do
  @moduledoc """
  Abstract Authoritex implementation for Getty authorities & vocabularies

  The Getty Vocabularies are published as [Linked Art](https://linked.art/model/)
  JSON-LD documents, with a SPARQL endpoint at `https://data.getty.edu/vocab/sparql`.

  * `fetch/1` reads the record's preferred label, all of its names, and the data
    needed for its hint (preferred biographies for ULAN, the parent hierarchy for
    TGN) with a single SPARQL query, then builds the hint with the implementing
    module's `fetch_hint/2`.
  * `search/2` first looks for records with a name (preferred or alternate) that
    exactly matches the query (in a few case variations). If there are none, it
    falls back to a substring search of the records' preferred labels. The new
    endpoint has no full-text index, so the fallback has to scan every label in the
    vocabulary; it is slow and is cut off after a configurable timeout:

        config :authoritex, getty_search_timeout: 15_000

  ## Options for `use Authoritex.Getty.Base`

  * `:subauthority` -- the vocabulary's path segment (e.g., `"aat"`)
  * `:code` -- the authority's short code (default: the subauthority)
  * `:description` -- the authority's description
  * `:name` -- the vocabulary's name, used as the hint by `Authoritex.Getty`
  * `:scope` -- a SPARQL graph pattern restricting `?s` to records in this vocabulary

  Implementing modules can override `fetch_hint/2` (given the record's URI and the
  data described in `fetch/2`) and `search_hints/1` (given a list of URIs, returning
  a map of URI to hint).
  """

  alias Authoritex.HTTP.Client, as: HttpClient

  require Logger

  @sparql_endpoint "https://data.getty.edu/vocab/sparql"
  @preferred_biography "http://vocab.getty.edu/aat/300460396"
  @preferred_parent "http://vocab.getty.edu/aat/300449152"
  @default_timeout 15_000

  @sparql_prefixes """
  PREFIX crm: <http://www.cidoc-crm.org/cidoc-crm/>
  PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#>
  PREFIX hint: <http://aws.amazon.com/neptune/vocab/v01/QueryHints#>
  """

  defmacro __using__(use_opts) do
    quote bind_quoted: [
            subauthority: use_opts[:subauthority],
            code: use_opts[:code] || use_opts[:subauthority],
            description: use_opts[:description],
            name: use_opts[:name] || use_opts[:description],
            scope: use_opts[:scope]
          ] do
      @behaviour Authoritex

      @http_uri "http://vocab.getty.edu/#{subauthority}/"
      @prefix "#{subauthority}:"
      @scope scope
      @vocabulary_name name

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

      @doc "The URI prefix and SPARQL graph pattern identifying records in this vocabulary"
      def scope, do: {@http_uri, @scope}

      @impl Authoritex
      def fetch(@prefix <> id), do: fetch(@http_uri <> id)
      def fetch(id), do: Authoritex.Getty.Base.fetch(id, &fetch_hint/2)

      @impl Authoritex
      def search(query, max_results \\ 30) do
        with {:ok, results} <- Authoritex.Getty.Base.find(query, max_results, [scope()]) do
          hints = results |> Enum.map(& &1.id) |> search_hints()

          {:ok, Enum.map(results, &Map.put(&1, :hint, Map.get(hints, &1.id)))}
          |> Authoritex.search_results()
        end
      end

      @doc "Returns the hint for a fetched record"
      def fetch_hint(_id, _data), do: nil

      @doc "Returns a map of URI => hint for a list of search result URIs"
      def search_hints(_ids), do: %{}

      defoverridable fetch_hint: 2, search_hints: 1
    end
  end

  @doc """
  Fetches a record with a single SPARQL query and turns it into an `Authoritex.Record`,
  using `hint_fun` (called with the id and the record's data) to produce the hint.

  The data is a map containing:

  * `:label` -- the preferred label
  * `:names` -- all of the record's names, preferred and alternate
  * `:biographies` -- the record's preferred biographies (ULAN only)
  * `:parents` -- a map of place URI => list of `%{id:, label:, preferred?:}` parents
    for every place in the record's ancestry (TGN only; see `parent_map/1`)
  """
  def fetch(id, hint_fun) do
    with {:ok, %{label: label} = data} <- fetch_data(id) do
      hint = hint_fun.(id, data)

      {:ok,
       %{
         id: id,
         label: label,
         qualified_label: qualify(label, hint),
         hint: hint,
         variants: data.names |> Enum.reject(&(&1 == label)) |> Enum.uniq() |> Enum.sort(),
         related: []
       }}
      |> Authoritex.fetch_result()
    end
  end

  defp fetch_data(id) do
    if Regex.match?(~r/^http:\/\/vocab\.getty\.edu\/[a-z]+\/[^\s<>"{}|\\^`]+$/, id) do
      """
      SELECT ?kind ?c ?p ?value ?preferred WHERE {
        BIND(<#{id}> AS ?s)
        {
          ?s rdfs:label ?value .
          BIND("label" AS ?kind)
        } UNION {
          ?s crm:P1_is_identified_by ?n .
          ?n a crm:E33_E41_Linguistic_Appellation ;
             crm:P190_has_symbolic_content ?value .
          BIND("name" AS ?kind)
        } UNION {
          ?s crm:P67i_is_referred_to_by ?b .
          ?b crm:P2_has_type <#{@preferred_biography}> ;
             crm:P190_has_symbolic_content ?value .
          BIND("biography" AS ?kind)
        } UNION {
          #{parent_pattern()}
          BIND("parent" AS ?kind)
        }
      }
      """
      |> sparql()
      |> to_data()
    else
      {:error, 404}
    end
  end

  defp to_data({:ok, rows}) do
    case Enum.find(rows, &(&1["kind"] == "label")) do
      nil ->
        {:error, 404}

      %{"value" => label} ->
        {:ok,
         %{
           label: label,
           names: values(rows, "name"),
           biographies: values(rows, "biography"),
           parents: rows |> Enum.filter(&(&1["kind"] == "parent")) |> parent_map()
         }}
    end
  end

  defp to_data(other), do: other

  defp values(rows, kind) do
    for %{"kind" => ^kind, "value" => value} <- rows, do: value
  end

  @doc """
  A SPARQL pattern binding `?c` to `?s` and each of its ancestors, `?p` to each of
  `?c`'s parents, `?value` to the parent's label, and `?preferred` to whether the
  parent is classified as a preferred parent.

  The classification is attached to the parent place itself, not to the link, so
  `?preferred` means "is the preferred parent of *some* place." It can't always
  identify the preferred parent of a place with more than one parent.
  """
  def parent_pattern do
    """
    ?s crm:P89_falls_within* ?c .
    ?c crm:P89_falls_within ?p .
    ?p rdfs:label ?value .
    BIND(EXISTS { ?p crm:P2_has_type <#{@preferred_parent}> } AS ?preferred)
    """
  end

  @doc "Groups `parent_pattern/0` bindings into a map of place URI => list of parents"
  def parent_map(bindings) do
    Enum.group_by(
      bindings,
      & &1["c"],
      &%{id: &1["p"], label: &1["value"], preferred?: &1["preferred"] == "true"}
    )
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
  within the given scopes (a list of `{uri_prefix, sparql_pattern}` tuples).
  """
  def find(query, max_results, scopes) do
    case words(query) do
      [] ->
        {:ok, []}

      words ->
        results =
          with {:ok, []} <- exact_search(query, max_results, scopes) do
            fallback_search(words, max_results, scopes)
          end

        rank(results, query, max_results)
    end
  end

  defp exact_search(query, max_results, scopes) do
    values = query |> exact_forms() |> Enum.map_join(" ", &~s("#{escape(&1)}"))

    """
    SELECT DISTINCT ?s ?name WHERE {
      VALUES ?q { #{values} }
      ?n crm:P190_has_symbolic_content ?q .
      ?s crm:P1_is_identified_by ?n ;
         rdfs:label ?name .
      #{scope_pattern(scopes)}
    } LIMIT #{max_results}
    """
    |> sparql()
    |> to_results()
  end

  defp fallback_search(words, max_results, scopes) do
    scopes
    |> Task.async_stream(&fallback_search_scope(words, max_results, &1),
      timeout: :infinity,
      ordered: true
    )
    |> Enum.reduce_while({:ok, []}, fn
      {:ok, {:ok, results}}, {:ok, acc} -> {:cont, {:ok, acc ++ results}}
      {:ok, {:error, _} = error}, _ -> {:halt, error}
    end)
  end

  defp fallback_search_scope(words, max_results, scope) do
    timeout = Application.get_env(:authoritex, :getty_search_timeout, @default_timeout)
    filter = Enum.map_join(words, " && ", &~s{CONTAINS(LCASE(?name), "#{escape(&1)}")})

    """
    SELECT DISTINCT ?s ?name WHERE {
      hint:Query hint:queryTimeout #{timeout} .
      #{scope_pattern([scope])}
      ?s rdfs:label ?name .
      FILTER(#{filter})
    } LIMIT #{max_results}
    """
    |> sparql(retry: false, receive_timeout: timeout + 10_000)
    |> case do
      {:error, :timeout} ->
        Logger.warning("Getty search for #{inspect(Enum.join(words, " "))} timed out")
        {:ok, []}

      other ->
        to_results(other)
    end
  end

  defp scope_pattern([{prefix, pattern}]) do
    ~s|#{pattern} FILTER(STRSTARTS(STR(?s), "#{prefix}"))|
  end

  defp scope_pattern(scopes) do
    Enum.map_join(scopes, " UNION ", fn scope -> "{ #{scope_pattern([scope])} }" end)
  end

  defp to_results({:ok, bindings}) do
    {:ok, Enum.map(bindings, &%{id: &1["s"], label: &1["name"]})}
  end

  defp to_results(other), do: other

  defp rank({:ok, results}, query, max_results) do
    q = String.downcase(String.trim(query))

    {:ok,
     results
     |> Enum.uniq_by(& &1.id)
     |> Enum.sort_by(fn %{label: label} ->
       l = String.downcase(label)

       cond do
         l == q -> {0, l}
         String.starts_with?(l, q) -> {1, l}
         true -> {2, l}
       end
     end)
     |> Enum.take(max_results)}
  end

  defp rank(other, _, _), do: other

  @doc false
  def words(query) do
    ~r/[\p{L}\p{N}'-]+/u
    |> Regex.scan(String.downcase(query))
    |> List.flatten()
  end

  @minor_words ~w(a an and as at by de del der des di du for in la le of on or the to van von y)

  @doc false
  # The case variations of the query to look for as exact name matches, including
  # an inverted "Last, First" form for multi-word queries
  def exact_forms(query) do
    query = query |> String.trim() |> String.replace(~r/\s+/, " ")
    words = String.split(query, " ")
    titled = Enum.map_join(words, " ", &capitalize/1)

    headline =
      words
      |> Enum.with_index()
      |> Enum.map_join(" ", fn
        {word, 0} -> capitalize(word)
        {word, _} -> if String.downcase(word) in @minor_words, do: word, else: capitalize(word)
      end)

    inverted =
      case String.split(titled, " ") do
        [_] -> []
        parts -> ["#{List.last(parts)}, #{parts |> Enum.drop(-1) |> Enum.join(" ")}"]
      end

    [query, String.downcase(query), capitalize(query), titled, headline | inverted]
    |> Enum.uniq()
  end

  defp capitalize(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp capitalize(""), do: ""

  @doc "Escapes a string for use in a SPARQL string literal"
  def escape(term) do
    term
    |> String.replace("\\", "\\\\")
    |> String.replace("\"", "\\\"")
    |> String.replace(~r/[\r\n\t]+/, " ")
  end

  @doc """
  Runs a SPARQL query against the Getty endpoint, returning a list of bindings
  (maps of variable name to value).
  """
  def sparql(query, opts \\ []) do
    query =
      (@sparql_prefixes <> query)
      |> String.replace(~r"\n\s*", " ")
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

  # The gateway reports Neptune's query timeout as a JSON error document (which Req
  # may already have decoded) wrapping a `TimeLimitExceededException`
  defp parse_sparql_result({:ok, %{status: status, body: body}}) do
    body = if is_binary(body), do: body, else: inspect(body)

    if String.contains?(body, "TimeLimitExceededException"),
      do: {:error, :timeout},
      else: {:error, status}
  end

  defp parse_sparql_result({:error, %{reason: :timeout}}), do: {:error, :timeout}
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
