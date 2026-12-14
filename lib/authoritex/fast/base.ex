# credo:disable-for-this-file Credo.Check.Refactor.LongQuoteBlocks
defmodule Authoritex.FAST.Base do
  @moduledoc "Abstract Authoritex implementation for FAST authorities & vocabularies"

  defmacro __using__(use_opts) do
    quote bind_quoted: [
            code: use_opts[:code],
            desc: use_opts[:description],
            subauthority: use_opts[:subauthority],
            http_uri: "http://id.worldcat.org/fast",
            assign_id: "fs"
          ] do
      use Authoritex

      alias Authoritex.HTTP.Client, as: HttpClient

      import SweetXml, only: [sigil_x: 2]

      @impl Authoritex
      def can_resolve?(unquote(http_uri) <> "/" <> _), do: true
      def can_resolve?(unquote(assign_id) <> _ = id), do: Regex.match?(~r/(^fst?0*\d*$)/, id)
      def can_resolve?(_), do: false

      @impl Authoritex
      def code, do: unquote(code)

      @impl Authoritex
      def description, do: unquote(desc)

      @impl Authoritex
      def fetch(unquote(assign_id) <> _rest = id) do
        uri_id_for_fast_id(unquote(http_uri), id)
        |> fetch()
      end

      def fetch(unquote(http_uri) <> "/fst0" <> id = original_uri) do
        (unquote(http_uri) <> "/" <> String.trim_leading(id, "0"))
        |> fetch()
        |> maybe_add_replaced_by(original_uri)
      end

      def fetch(unquote(http_uri) <> "/fst" <> id = original_uri) do
        (unquote(http_uri) <> "/" <> id)
        |> fetch()
        |> maybe_add_replaced_by(original_uri)
      end

      def fetch(unquote(http_uri) <> "/0" <> id = original_uri) do
        (unquote(http_uri) <> "/" <> String.trim_leading(id, "0"))
        |> fetch()
        |> maybe_add_replaced_by(original_uri)
      end

      def fetch(unquote(http_uri) <> "/" <> id = uri) do
        "https://fast.oclc.org/FAST/#{id}/rdf.xml"
        |> HttpClient.get(
          headers: [{"Accept", "application/xml"}, {"Content-Type", "application/json;"}]
        )
        |> case do
          {:ok, response} ->
            parse_fetch_result(response)

          {:error, error} ->
            {:error, error}
        end
        |> Authoritex.fetch_result()
      end

      @impl Authoritex
      def normalize(
            "https://" <> unquote(String.replace_prefix(http_uri, "http://", "")) <> "/" <> id
          ),
          do: normalize_fast_id(id)

      def normalize(unquote(http_uri) <> "/" <> id), do: normalize_fast_id(id)
      def normalize(unquote(assign_id) <> _ = id), do: normalize_fast_id(id)
      def normalize(_), do: nil

      @impl Authoritex
      def search(query, max_results \\ 20) do
        HttpClient.get(
          "https://fast.oclc.org/searchfast/fastsuggest?" <>
            "query=#{conform_query_to_spec(query)}" <>
            "&query_index=#{unquote(subauthority)}" <>
            "&suggest=autoSubject" <>
            "&queryReturn=#{unquote(subauthority)},idroot,auth,type" <>
            "&rows=#{max_results}",
          headers: [{"Accept", "application/json"}, {"Content-Type", "application/json"}]
        )
        |> case do
          {:ok, %{body: response, status: 200}} ->
            {:ok, parse_search_result(response)}

          {:ok, response} ->
            {:error, response.status}

          {:error, error} ->
            {:error, error}
        end
        |> Authoritex.search_results()
      end

      defp parse_fetch_result(%{body: response, status: 200}) do
        with doc <- SweetXml.parse(response) do
          case doc |> SweetXml.xpath(~x"/rdf:RDF") do
            nil ->
              {:error, {:bad_response, "PROBLEM"}}

            rdf ->
              result =
                SweetXml.xpath(rdf, ~x"./rdf:Description[1]",
                  id: ~x"./@rdf:about"s,
                  label: ~x"./skos:prefLabel/text()"s,
                  qualified_label: ~x"./skos:prefLabel/text()"s,
                  hint: ~x"./no_hint/text()",
                  variants: ~x"./skos:altLabel/text()"sl
                )

              {:ok, %{result | id: "http://id.worldcat.org/fast/#{result.id}"}}
          end
        end
      rescue
        _ -> {:error, {:bad_response, "OTHER PROBLEM"}}
      end

      defp parse_fetch_result(%{body: response, status: 404}),
        do: {:error, 404}

      defp parse_search_result(response) do
        response
        |> get_in(["response", "docs"])
        |> Enum.map(&handle_result/1)
      end

      defp handle_result(%{"type" => "auth"} = result) do
        %{
          id: uri_id_for_fast_id("http://id.worldcat.org/fast", Map.get(result, "idroot")),
          label: Map.get(result, "auth"),
          hint: nil
        }
      end

      defp handle_result(%{"type" => "alt"} = result) do
        alternative_label = %{
          id: uri_id_for_fast_id("http://id.worldcat.org/fast", Map.get(result, "idroot")),
          label: Map.get(result, "auth"),
          hint: Map.get(result, unquote(subauthority)) |> List.first()
        }
      end

      defp conform_query_to_spec(query) when is_binary(query) do
        query
        |> String.replace(~r/\-|\(|\)|:/, "")
        |> URI.encode()
      end

      defp normalize_fast_id(id) do
        if Regex.match?(~r/^(fst?)?0*\d+$/, id),
          do: uri_id_for_fast_id(unquote(http_uri), id),
          else: nil
      end

      defp uri_id_for_fast_id(base_uri, [fast_id]), do: uri_id_for_fast_id(base_uri, fast_id)

      defp uri_id_for_fast_id(base_uri, fast_id) do
        add_trailing_slash(base_uri) <> String.replace(fast_id, ~r/(^fst?0*)/, "")
      end

      defp add_trailing_slash(str) do
        case String.last(str) do
          "/" -> str
          _ -> str <> "/"
        end
      end

      defp maybe_add_replaced_by({:ok, %{id: id}} = result, id), do: result

      defp maybe_add_replaced_by({:ok, result}, original_id) do
        {:ok,
         result
         |> Map.put(:related, replaced_by: result.id)
         |> Map.put(:id, original_id)}
      end

      defp maybe_add_replaced_by(result, _original_id), do: result
    end
  end
end
