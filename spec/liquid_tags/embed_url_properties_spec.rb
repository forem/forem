require "rails_helper"

RSpec.describe "Liquid embed URL property invariants" do # rubocop:disable RSpec/DescribeClass
  let(:context) { Liquid::Context.new }

  describe YoutubeTag do
    it "is invariant to query-parameter order across 200 randomized YouTube URLs" do
      rng = Random.new(111_222)
      hosts = %w[https://www.youtube.com/watch https://youtube.com/watch https://m.youtube.com/watch]
      extra_params = %w[t=42s feature=youtu.be list=PL12345 si=abc123 ab_channel=DEV]

      200.times do |i|
        video_id = Array.new(11) { [*"a".."z", *"A".."Z", *"0".."9", "_", "-"].sample(random: rng) }.join
        host = hosts.sample(random: rng)
        params_a = ["v=#{video_id}"] + extra_params.sample(rng.rand(1..3), random: rng)
        params_b = params_a.shuffle(random: rng)

        url_a = "#{host}?#{params_a.join('&')}"
        url_b = "#{host}?#{params_b.join('&')}"

        html_a = Liquid::Template.parse("{% youtube #{url_a} %}").render(context)
        html_b = Liquid::Template.parse("{% youtube #{url_b} %}").render(context)

        expect(html_a).to eq(html_b), "Order-dependent output at #{i}:\nA: #{url_a}\nB: #{url_b}"
        expect(html_a).to include(video_id)
      end
    end

    it "never raises NoMethodError or URI::Error on malformed/blank inputs" do
      malformed = ["", "   ", "not a url", "https://youtube.com/watch", "https://youtube.com/watch?foo=bar", "http://[invalid"]
      malformed.each do |input|
        expect do
          Liquid::Template.parse("{% youtube #{input} %}").render(context)
        rescue StandardError => e
          expect(e).not_to be_a(NoMethodError)
          expect(e).not_to be_a(URI::Error)
        end.not_to raise_error
      end
    end
  end

  describe SpotifyTag do
    it "normalizes locale-prefixed and standard Spotify URLs identically across 200 randomized tracks" do
      rng = Random.new(333_444)
      locales = %w[intl-es intl-fr intl-de intl-pt intl-ja]

      200.times do |i|
        track_id = Array.new(22) { [*"a".."z", *"A".."Z", *"0".."9"].sample(random: rng) }.join
        locale = locales.sample(random: rng)

        plain_url = "https://open.spotify.com/track/#{track_id}"
        locale_url = "https://open.spotify.com/#{locale}/track/#{track_id}?si=xyz"

        html_plain = Liquid::Template.parse("{% spotify #{plain_url} %}").render(context)
        html_locale = Liquid::Template.parse("{% spotify #{locale_url} %}").render(context)

        expect(html_locale).to eq(html_plain), "Locale mismatch at #{i}:\nplain: #{plain_url}\nlocale: #{locale_url}"
        expect(html_plain).to include(track_id)
      end
    end
  end
end
