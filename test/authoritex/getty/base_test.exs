defmodule Authoritex.Getty.BaseTest do
  use ExUnit.Case, async: true
  use ExVCR.Mock, adapter: ExVCR.Adapter.Finch

  defmodule TestAuthority do
    use Authoritex.Getty.Base,
      subauthority: "base",
      code: "gettybase",
      description: "Getty Base Test"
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
    assert TestAuthority.reconciliation_type() == "/base"
  end

  test "search ranks exact, then leading, then other matches, each by score" do
    use_cassette "gettybase_ranking", custom: true do
      assert {:ok, results} = TestAuthority.search("chicago", 3)

      assert Enum.map(results, &{&1.id, &1.label}) == [
               {"http://vocab.getty.edu/base/2", "Chicago"},
               {"http://vocab.getty.edu/base/4", "Chicago Heights"},
               {"http://vocab.getty.edu/base/1", "Chicago River"}
             ]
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
end
