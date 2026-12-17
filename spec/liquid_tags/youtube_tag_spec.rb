require "rails_helper"

RSpec.describe YoutubeTag, type: :liquid_tag do
  describe "#id" do
    let(:valid_id) { "vKeCr-MAyH4" }

    def generate_tag(input)
      Liquid::Template.parse("{% embed #{input} %}").render
    end

    it "accepts a short URL" do
      result = generate_tag("https://youtu.be/#{valid_id}")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
    end

    it "accepts a short URL with 'si' parameter" do
      result = generate_tag("https://youtu.be/#{valid_id}?si=FPFWKE9g0PhQjAUE")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
    end

    it "accepts a short URL with 't' parameter" do
      result = generate_tag("https://youtu.be/#{valid_id}?t=231")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}?start=231")
    end

    it "accepts a short URL with both 'si' and 't' parameters" do
      result = generate_tag("https://youtu.be/#{valid_id}?si=FPFWKE9g0PhQjAUE&t=231")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}?start=231")
    end

    it "accepts a full URL with 'v' parameter" do
      result = generate_tag("https://www.youtube.com/watch?v=#{valid_id}")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
    end

    it "accepts a full URL with 'v' and 't' parameters" do
      result = generate_tag("https://www.youtube.com/watch?v=#{valid_id}&t=231s")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}?start=231")
    end

    it "accepts a full URL with 'si' and 'v' parameters in different order" do
      result = generate_tag("https://www.youtube.com/watch?si=FPFWKE9g0PhQjAUE&v=#{valid_id}")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
    end

    it "accepts a YouTube Shorts URL" do
      result = generate_tag("https://www.youtube.com/shorts/#{valid_id}")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
    end

    it "uses a vertical aspect ratio for YouTube Shorts" do
      result = generate_tag("https://www.youtube.com/shorts/#{valid_id}")
      expect(result).to include("width: 100%; height: auto; aspect-ratio: 9 / 16")
      expect(result).to include('width="315"')
      expect(result).to include('height="560"')
    end

    it "uses a horizontal aspect ratio for regular videos" do
      result = generate_tag("https://www.youtube.com/watch?v=#{valid_id}")
      expect(result).to include("width: 100%; height: auto; aspect-ratio: 16 / 9")
      expect(result).to include('width="710"')
      expect(result).to include('height="399"')
    end

    it "accepts a YouTube Shorts URL with query parameters" do
      result = generate_tag("https://www.youtube.com/shorts/#{valid_id}?si=FPFWKE9g0PhQjAUE")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
    end

    it "accepts a YouTube Live URL" do
      result = generate_tag("https://www.youtube.com/live/#{valid_id}")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
    end

    it "accepts an embed URL as copied from an iframe" do
      result = generate_tag("https://www.youtube.com/embed/#{valid_id}")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
    end

    it "keeps the start time of an embed URL" do
      result = generate_tag("https://www.youtube.com/embed/#{valid_id}?start=70")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}?start=70")
    end

    it "accepts a privacy-enhanced embed URL" do
      result = generate_tag("https://www.youtube-nocookie.com/embed/#{valid_id}")
      expect(result).to include("https://www.youtube-nocookie.com/embed/#{valid_id}")
      expect(result).not_to include("https://www.youtube.com/embed/")
    end

    it "keeps the nocookie origin for a start time" do
      result = generate_tag("https://www.youtube-nocookie.com/embed/#{valid_id}?start=70")
      expect(result).to include("https://www.youtube-nocookie.com/embed/#{valid_id}?start=70")
    end

    it "renders a regular youtube.com URL with the standard origin" do
      result = generate_tag("https://www.youtube.com/watch?v=#{valid_id}")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
      expect(result).not_to include("youtube-nocookie.com")
    end

    it "does not pick the nocookie origin from query text" do
      result = generate_tag("https://www.youtube.com/watch?v=#{valid_id}&x=youtube-nocookie.com")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
      expect(result).not_to include("youtube-nocookie.com")
    end

    it "accepts a legacy /v/ URL" do
      result = generate_tag("https://www.youtube.com/v/#{valid_id}")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
    end

    it "reads a start time given in the URL fragment" do
      result = generate_tag("https://www.youtube.com/watch?v=#{valid_id}#t=1m10s")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}?start=70")
    end

    it "normalizes uppercase time markers in start times" do
      result = generate_tag("https://www.youtube.com/watch?v=#{valid_id}#t=1M10S")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}?start=70")
    end

    it "matches mixed-case YouTube hostnames" do
      result = generate_tag("https://www.YouTube.com/embed/#{valid_id}")
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
    end

    it "preserves the nocookie origin for scheme-relative URLs" do
      result = generate_tag("//www.youtube-nocookie.com/embed/#{valid_id}")
      expect(result).to include("https://www.youtube-nocookie.com/embed/#{valid_id}")
    end

    it "uses the portrait Shorts layout for youtube-nocookie Shorts URLs" do
      result = generate_tag("https://www.youtube-nocookie.com/shorts/#{valid_id}")
      expect(result).to include("https://www.youtube-nocookie.com/embed/#{valid_id}")
      expect(result).to include('width="315"')
      expect(result).to include('height="560"')
    end

    it "does not treat an embedded playlist as a video id" do
      expect do
        generate_tag("https://www.youtube.com/embed/videoseries?list=PLabc")
      end.to raise_error(StandardError, "Invalid YouTube URL")
    end

    it "accepts an ID only" do
      result = Liquid::Template.parse("{% youtube #{valid_id} %}").render
      expect(result).to include("https://www.youtube.com/embed/#{valid_id}")
    end

    it "raises an error for invalid IDs" do
      expect do
        generate_tag("invalid-id")
      end.to raise_error(StandardError)
    end

    it "raises an error for invalid URLs" do
      stub_request(:any, "https://example.com/not-a-youtube-url").to_return(status: 404)
      expect do
        generate_tag("https://example.com/not-a-youtube-url")
      end.to raise_error(StandardError)
    end
  end
end
