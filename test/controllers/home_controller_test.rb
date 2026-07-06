require "test_helper"

class HomeControllerTest < ActionDispatch::IntegrationTest
  test "should get index" do
    host! "openvisit.ca"
    get home_index_url
    assert_response :success
  end
end
