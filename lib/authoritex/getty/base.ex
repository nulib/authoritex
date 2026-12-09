defmodule Authoritex.Getty.Base do
  @moduledoc """
  Abstract Authoritex implementation for Getty authorities & vocabularies

  The Getty Vocabularies are published as [Linked Art](https://linked.art/model/)
  JSON-LD documents, with a SPARQL endpoint at `https://data.getty.edu/vocab/sparql`.

  * `fetch/1` reads the record's preferred label, all of its names, and its hint
    data with a single SPARQL query.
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

  Each search query finds its matches in a subquery and attaches each match's hint
  data with `OPTIONAL`, so a search takes one query (two if it falls back), and each
  row of the result is a match: `?s` and `?name`, plus the hint variables, if any.

  ## Hints

  Implementing modules can override two functions to provide hints:

  * `hint_pattern/0` returns a SPARQL graph pattern (or `nil`) that, given a bound
    `?s`, produces the rows needed to build `?s`'s hint. It may bind any of `?c`,
    `?p`, `?value`, and `?preferred`.
  * `hints/2` is given a list of URIs and the rows (as maps of variable name to
    value, including `"s"`) for those URIs, and returns a map of URI => hint. A row
    in which the pattern matched nothing binds none of the hint variables.
  """

  alias Authoritex.HTTP.Client, as: HttpClient

  require Logger

  @sparql_endpoint "https://data.getty.edu/vocab/sparql"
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
      def fetch(id), do: Authoritex.Getty.Base.fetch(id, __MODULE__)

      @impl Authoritex
      def search(query, max_results \\ 30) do
        with {:ok, results, rows} <-
               Authoritex.Getty.Base.find(query, max_results, [scope()], hint_pattern()) do
          hints = results |> Enum.map(& &1.id) |> hints(rows)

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
    if Regex.match?(~r/^http:\/\/vocab\.getty\.edu\/[a-z]+\/[^\s<>"{}|\\^`]+$/, id) do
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
  within the given scopes (a list of `{uri_prefix, sparql_pattern}` tuples),
  returning `{:ok, results, hint_rows}`. If `hint_pattern` is given, each query
  includes the rows it produces for every match (see the module documentation).
  """
  def find(query, max_results, scopes, hint_pattern \\ nil) do
    case words(query) do
      [] ->
        {:ok, [], []}

      words ->
        results =
          with {:ok, [], _} <- exact_search(query, max_results, scopes, hint_pattern) do
            fallback_search(words, max_results, scopes, hint_pattern)
          end

        case results do
          {:ok, results, rows} -> {:ok, rank(results, query, max_results), rows}
          other -> other
        end
    end
  end

  defp exact_search(query, max_results, scopes, hint_pattern) do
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
    |> with_hints(hint_pattern)
    |> sparql()
    |> to_results()
  end

  defp fallback_search(words, max_results, scopes, hint_pattern) do
    scopes
    |> Task.async_stream(&fallback_search_scope(words, max_results, &1, hint_pattern),
      timeout: :infinity,
      ordered: true
    )
    |> Enum.reduce_while({:ok, [], []}, fn
      {:ok, {:ok, results, rows}}, {:ok, acc, acc_rows} ->
        {:cont, {:ok, acc ++ results, acc_rows ++ rows}}

      {:ok, {:error, _} = error}, _ ->
        {:halt, error}
    end)
  end

  defp fallback_search_scope(words, max_results, scope, hint_pattern) do
    timeout = Application.get_env(:authoritex, :getty_search_timeout, @default_timeout)
    filter = Enum.map_join(words, " && ", &~s{CONTAINS(LCASE(?name), "#{escape(&1)}")})

    """
    SELECT DISTINCT ?s ?name WHERE {
      #{scope_pattern([scope])}
      ?s rdfs:label ?name .
      FILTER(#{filter})
    } LIMIT #{max_results}
    """
    |> with_hints(hint_pattern, "hint:Query hint:queryTimeout #{timeout} .")
    |> sparql(retry: false, receive_timeout: timeout + 10_000)
    |> case do
      {:error, :timeout} ->
        Logger.warning("Getty search for #{inspect(Enum.join(words, " "))} timed out")
        {:ok, [], []}

      other ->
        to_results(other)
    end
  end

  # Wraps a search query (selecting ?s and ?name) as a subquery, attaching the hint
  # pattern's bindings to each match with OPTIONAL
  defp with_hints(subquery, hint_pattern, prologue \\ "") do
    hints =
      case hint_pattern do
        nil -> ""
        pattern -> "OPTIONAL {\n#{pattern}\n}"
      end

    """
    SELECT ?s ?name ?c ?p ?value ?preferred WHERE {
      #{prologue}
      {
        #{subquery}
      }
      #{hints}
    }
    """
  end

  defp scope_pattern([{prefix, pattern}]) do
    ~s|#{pattern} FILTER(STRSTARTS(STR(?s), "#{prefix}"))|
  end

  defp scope_pattern(scopes) do
    Enum.map_join(scopes, " UNION ", fn scope -> "{ #{scope_pattern([scope])} }" end)
  end

  defp to_results({:ok, rows}) do
    results = rows |> Enum.uniq_by(& &1["s"]) |> Enum.map(&%{id: &1["s"], label: &1["name"]})
    {:ok, results, rows}
  end

  defp to_results(other), do: other

  defp rank(results, query, max_results) do
    q = String.downcase(String.trim(query))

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
    |> Enum.take(max_results)
  end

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
      |> String.trim()

    Logger.debug("SPARQL query:\n#{query}")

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
