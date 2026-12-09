defmodule Authoritex.Getty.BaseTest do
  use ExUnit.Case, async: true
  use ExVCR.Mock, adapter: ExVCR.Adapter.Finch

  import ExUnit.CaptureLog

  alias Authoritex.Getty.Base

  defmodule TestAuthority do
    use Authoritex.Getty.Base,
      subauthority: "base",
      code: "gettybase",
      description: "Getty Base Test",
      scope: "?s a crm:E21_Person ."
  end

  test "can_resolve?/1" do
    assert TestAuthority.can_resolve?("http://vocab.getty.edu/base/500019204")
    assert TestAuthority.can_resolve?("base:500019204")
    refute TestAuthority.can_resolve?("http://vocab.getty.edu/ulan/500019204")
  end

  test "introspection" do
    assert TestAuthority.code() == "gettybase"
    assert TestAuthority.description() == "Getty Base Test"
    assert TestAuthority.vocabulary_name() == "Getty Base Test"
    assert TestAuthority.scope() == {"http://vocab.getty.edu/base/", "?s a crm:E21_Person ."}
  end

  describe "query helpers" do
    test "words/1" do
      assert Base.words("  Palmer, Potter (1826-1902) ") == ["palmer", "potter", "1826-1902"]
      assert Base.words("O'Keeffe, Georgia") == ["o'keeffe", "georgia"]
      assert Base.words(" ,; ") == []
    end

    test "exact_forms/1" do
      assert Base.exact_forms("museum of  modern art") == [
               "museum of modern art",
               "Museum of modern art",
               "Museum Of Modern Art",
               "Museum of Modern Art",
               "Art, Museum Of Modern"
             ]

      assert Base.exact_forms("potter palmer") == [
               "potter palmer",
               "Potter palmer",
               "Potter Palmer",
               "Palmer, Potter"
             ]

      assert Base.exact_forms("Chicago") == ["Chicago", "chicago"]
    end

    test "escape/1" do
      assert Base.escape(~s(a "quoted" \\ term\n)) == ~s(a \\"quoted\\" \\\\ term )
    end
  end

  test "empty query" do
    assert TestAuthority.search(" ") == {:ok, []}
  end

  test "fetch rejects ids that aren't valid IRIs without querying" do
    assert TestAuthority.fetch("base:not a <valid> id") == {:error, 404}
  end

  describe "bad responses" do
    test "fetch" do
      use_cassette "gettybase_bad_200", custom: true do
        assert TestAuthority.fetch("http://vocab.getty.edu/base/500019204") ==
                 {:error, {:bad_response, "<h1>Getty is Busted</h1>"}}
      end
    end

    test "search" do
      use_cassette "gettybase_bad_200", custom: true do
        assert TestAuthority.search("Authority Busted") ==
                 {:error, {:bad_response, "<h1>Getty is Busted</h1>"}}
      end
    end
  end

  describe "errors" do
    test "fetch" do
      use_cassette "gettybase_500", custom: true do
        assert TestAuthority.fetch("http://vocab.getty.edu/base/500019204") == {:error, 500}
      end
    end

    test "search" do
      use_cassette "gettybase_500", custom: true do
        assert TestAuthority.search("Authority Down") == {:error, 500}
      end
    end
  end

  test "search fallback timeout" do
    use_cassette "gettybase_timeout", custom: true do
      assert capture_log(fn ->
               assert TestAuthority.search("Slow Search") == {:ok, []}
             end) =~ ~s(Getty search for "slow search" timed out)
    end
  end
end
