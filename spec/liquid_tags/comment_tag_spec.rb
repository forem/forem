require "rails_helper"
require "test_prof/recipes/rspec/let_it_be"

RSpec.describe CommentTag, type: :liquid_tag do
  before_all { RequestStore.clear! }

  let_it_be(:user) { create(:user, :without_profile, name: "TheUser", profile_image: nil) }
  let_it_be(:article_author) { create(:user, :without_profile, profile_image: nil) }
  let_it_be(:article, refind: true) do
    create(:article, user: article_author, title: "ArticleTitle", with_tags: false, with_main_image: false)
  end
  let_it_be(:comment, refind: true) do
    create(:comment, commentable: article, user: user, body_markdown: "TheComment")
  end

  before { Liquid::Template.register_tag("comment", described_class) }

  def generate_comment_tag(id_code)
    Liquid::Template.parse("{% comment #{id_code} %}")
  end

  context "when given valid id_code" do
    it "fetches the target comment and render properly" do
      liquid = generate_comment_tag(comment.id_code_generated)

      expect(liquid.render).to include(comment.body_markdown)
        .and include(user.name)
    end

    it "renders 'Comment not found' message if comment ID does not exist" do
      liquid = generate_comment_tag("nonexistentid")

      expect(liquid.render).to include("Comment not found or has been removed.")
    end
  end

  context "when rendered" do
    let(:rendered_tag) { generate_comment_tag(comment.id_code_generated).render }

    it "shows the comment date" do
      expect(rendered_tag).to include(comment.readable_publish_date)
    end

    it "links the comment date to the comment permalink" do
      expect(rendered_tag).to include(%(href="#{URL.comment(comment)}"))
    end

    it "embeds the comment published date" do
      expect(rendered_tag).to include(comment.decorate.readable_publish_date)
    end
  end

  context "with the legacy 'devcomment'" do
    before do
      Liquid::Template.register_tag("devcomment", described_class)
    end

    it "renders properly" do
      liquid = Liquid::Template.parse("{% devcomment #{comment.id_code_generated} %}")

      expect(liquid.render).to include(comment.body_markdown)
      expect(liquid.render).to include(user.name)
    end
  end

  context "when given invalid id_code" do
    it "raises an error" do
      expect do
        generate_comment_tag("Invalid%ID").render
      end.to raise_error(StandardError, "Invalid Comment ID or URL")
    end
  end

  context "when the comment is not publicly visible" do
    it "renders the missing message for a deleted comment" do
      comment.update_columns(deleted: true)
      rendered = generate_comment_tag(comment.id_code_generated).render

      expect(rendered).to include("Comment not found or has been removed.")
      expect(rendered).not_to include(comment.body_markdown)
    end

    it "renders the missing message for a comment hidden by the author" do
      comment.update_columns(hidden_by_commentable_user: true)
      rendered = generate_comment_tag(comment.id_code_generated).render

      expect(rendered).to include("Comment not found or has been removed.")
      expect(rendered).not_to include(comment.body_markdown)
    end

    it "renders the missing message for a comment below the hide score threshold" do
      comment.update_columns(score: Comment::HIDE_THRESHOLD - 1)
      rendered = generate_comment_tag(comment.id_code_generated).render

      expect(rendered).to include("Comment not found or has been removed.")
      expect(rendered).not_to include(comment.body_markdown)
    end

    it "renders the missing message for a comment on an unpublished article" do
      article.update_columns(published: false)
      rendered = generate_comment_tag(comment.id_code_generated).render

      expect(rendered).to include("Comment not found or has been removed.")
      expect(rendered).not_to include(comment.body_markdown)
      expect(rendered).not_to include(article.title)
    end

    it "renders the missing message for a comment on a scheduled article" do
      article.update_columns(published: true, published_at: 2.days.from_now)
      rendered = generate_comment_tag(comment.id_code_generated).render

      expect(rendered).to include("Comment not found or has been removed.")
      expect(rendered).not_to include(comment.body_markdown)
    end

    it "renders the missing message for a comment on an unpublished podcast episode" do
      unpublished_podcast = create(:podcast, published: false)
      episode = create(:podcast_episode, podcast: unpublished_podcast)
      episode_comment = create(:comment, commentable: episode, user: user, body_markdown: "EpisodeCommentBody")
      rendered = generate_comment_tag(episode_comment.id_code_generated).render

      expect(rendered).to include("Comment not found or has been removed.")
      expect(rendered).not_to include("EpisodeCommentBody")
    end

    it "renders the missing message for a comment on an unreachable podcast episode" do
      published_podcast = create(:podcast, published: true)
      unreachable_episode = create(:podcast_episode, podcast: published_podcast, reachable: false)
      episode_comment = create(:comment, commentable: unreachable_episode, user: user,
                                         body_markdown: "UnreachableEpisodeCommentBody")
      rendered = generate_comment_tag(episode_comment.id_code_generated).render

      expect(rendered).to include("Comment not found or has been removed.")
      expect(rendered).not_to include("UnreachableEpisodeCommentBody")
    end

    it "renders the missing message for an orphaned comment with no commentable" do
      comment.update_columns(commentable_id: nil, commentable_type: nil)
      rendered = generate_comment_tag(comment.id_code_generated).render

      expect(rendered).to include("Comment not found or has been removed.")
      expect(rendered).not_to include(comment.body_markdown)
    end
  end
end
