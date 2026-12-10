RSpec.shared_examples "PATCH /comments/:comment_id/hide or unhide" do |args|
  let(:commentable_author) { create(:user) }
  let(:article) { create(:article, user: commentable_author, with_tags: false) }
  let(:parent_comment) { create(:comment, commentable: article, user: commentable_author) }

  it "enforces authentication and authorization and updates hidden state for the commentable author",
     :aggregate_failures do
    patch "/comments/1/#{args[:path]}", headers: { HTTP_ACCEPT: "application/json" }
    expect(response).to have_http_status(:unauthorized)

    sign_in user
    expect do
      patch "/comments/#{parent_comment.id}/#{args[:path]}", headers: { HTTP_ACCEPT: "application/json" }
    end.to raise_error(Pundit::NotAuthorizedError)

    sign_in commentable_author
    patch "/comments/#{parent_comment.id}/#{args[:path]}", headers: { HTTP_ACCEPT: "application/json" }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq("hidden" => args[:hidden])
    expect(parent_comment.reload.hidden_by_commentable_user).to eq(args[:path] == "hide")
    expect(article.reload.any_comments_hidden).to eq(args[:path] == "hide")
  end
end
