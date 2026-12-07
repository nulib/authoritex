defmodule Authoritex.Getty.Base do
  @moduledoc """
  Abstract Authoritex implementation for Getty authorities & vocabularies

  The Getty Vocabularies are published as [Linked Art](https://linked.art/model/)
  JSON-LD documents, with a SPARQL endpoint at `https://data.getty.edu/vocab/sparql`
  (see the [documentation](https://data.getty.edu/vocabularies/docs/)).

  * `fetch/1` retrieves the record's JSON-LD document (via content negotiation on
    the `http://vocab.getty.edu/...` URI) and reads the label, alternate names, and
    (via the implementing module's `fetch_hint/2`) the hint from it.
  * `search/2` uses the [Getty Vocabularies Reconciliation
    Service](https://services.getty.edu/vocab/reconcile/) (which matches preferred and
    alternate names, word by word), then looks up hints for the results with the
    implementing module's `search_hints/1`. The SPARQL endpoint has no full-text
    index, so it can't be used for keyword search.

  ## Options for `use Authoritex.Getty.Base`

  * `:subauthority` -- the vocabulary's path segment (e.g., `"aat"`), which is also
    its reconciliation service type (e.g., `"/aat"`)
  * `:code` -- the authority's short code (default: the subauthority)
  * `:description` -- the authority's description
  * `:name` -- the vocabulary's name, used as the hint by `Authoritex.Getty`

  Implementing modules can override `fetch_hint/2` (given the record's URI and
  decoded JSON-LD document) and `search_hints/1` (given a list of URIs, returning a
  map of URI to hint).
  """

  alias Authoritex.HTTP.Client, as: HttpClient

  @sparql_endpoint "https://data.getty.edu/vocab/sparql"
  @reconciliation_endpoint "https://services.getty.edu/vocab/reconcile/"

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
      @behaviour Authoritex

      @http_uri "http://vocab.getty.edu/#{subauthority}/"
      @prefix "#{subauthority}:"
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

      @doc "The vocabulary's type in the Getty Vocabularies Reconciliation Service"
      def reconciliation_type, do: "/#{unquote(subauthority)}"

      @impl Authoritex
      def fetch(@prefix <> id), do: fetch(@http_uri <> id)
      def fetch(id), do: Authoritex.Getty.Base.fetch(id, &fetch_hint/2)

      @impl Authoritex
      def search(query, max_results \\ 30) do
        with {:ok, results} <-
               Authoritex.Getty.Base.find(query, max_results, reconciliation_type()) do
          hints = results |> Enum.map(& &1.id) |> search_hints()

          {:ok, Enum.map(results, &Map.put(&1, :hint, Map.get(hints, &1.id)))}
          |> Authoritex.search_results()
        end
      end

      @doc "Returns the hint for a fetched record"
      def fetch_hint(_id, _document), do: nil

      @doc "Returns a map of URI => hint for a list of search result URIs"
      def search_hints(_ids), do: %{}

      defoverridable fetch_hint: 2, search_hints: 1
    end
  end

  @doc """
  Fetches the JSON-LD document for `id` and turns it into an `Authoritex.Record`,
  using `hint_fun` (called with the id and the decoded document) to produce the hint.
  """
  def fetch(id, hint_fun) do
    with {:ok, document} <- fetch_document(id) do
      label = document["_label"]
      hint = hint_fun.(id, document)

      {:ok,
       %{
         id: id,
         label: label,
         qualified_label: qualify(label, hint),
         hint: hint,
         variants: variants(document, label),
         related: []
       }}
      |> Authoritex.fetch_result()
    end
  end

  @doc "Fetches and decodes the JSON-LD document for a Getty URI"
  def fetch_document(id) do
    case HttpClient.get(id, headers: [{"accept", "application/ld+json"}]) do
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

  defp variants(document, label) do
    document
    |> Map.get("identified_by", [])
    |> Enum.filter(&(&1["type"] == "Name"))
    |> Enum.map(& &1["content"])
    |> Enum.filter(&is_binary/1)
    |> Enum.reject(&(&1 == label))
    |> Enum.uniq()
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
