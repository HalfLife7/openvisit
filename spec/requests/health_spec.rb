require "rails_helper"

# /up gates every Kamal deploy (kamal-proxy only switches traffic to a
# container whose /up returns 200) and backs the uptime monitor. Phase 2
# Step 1: it also refuses a database login that RLS does not bind.
RSpec.describe "Health check", type: :request do
  it "passes as the test suite's runtime login" do
    get "/up"
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq("ok")
  end

  it "fails with 503 on an unsafe database login, without naming the problem" do
    allow(DatabaseRoleCheck).to receive(:problems).and_return([ "superuser" ])

    get "/up"

    expect(response).to have_http_status(:service_unavailable)
    expect(response.body).not_to include("superuser")
  end

  it "fails with 503 when the database is unreachable" do
    allow(DatabaseRoleCheck).to receive(:problems).and_raise(ActiveRecord::ConnectionNotEstablished)

    get "/up"

    expect(response).to have_http_status(:service_unavailable)
  end

  # kamal-proxy and uptime monitors are not modern browsers: /up must never
  # sit behind ApplicationController's allow_browser.
  it "answers clients that allow_browser would turn away" do
    get "/up", headers: { "User-Agent" => "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " \
                                          "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/80.0.3987.0 Safari/537.36" }
    expect(response).to have_http_status(:ok)
  end
end
