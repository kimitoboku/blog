# frozen_string_literal: true

require "cgi"
require "fileutils"
require "jekyll"
require "net/http"
require "nokogiri"
require "uri"
require "yaml"

module LinkCard
  CACHE_PATH = File.join(".jekyll-cache", "link_cards.yml")
  CACHE_TTL = 7 * 24 * 60 * 60
  MAX_BODY_BYTES = 512 * 1024
  MAX_REDIRECTS = 3
  USER_AGENT = "Mozilla/5.0 (compatible; kimitoboku-blog-link-card/1.0; +https://blog.techack.net)"
  TAG_PATTERN = /\{%-?\s*link_card\s+(.+?)\s*-?%\}/m

  class << self
    def cache
      @cache ||= load_cache
    end

    def load_cache
      return {} unless File.file?(CACHE_PATH)

      YAML.safe_load(File.read(CACHE_PATH)) || {}
    rescue StandardError
      {}
    end

    def save_cache
      FileUtils.mkdir_p(File.dirname(CACHE_PATH))
      File.write(CACHE_PATH, cache.to_yaml)
    end

    def fetch_missing(urls)
      changed = false

      urls.uniq.each do |url|
        entry = cache[url]
        next if entry && entry["fetched_at"].to_i > Time.now.to_i - CACHE_TTL

        cache[url] = fetch(url)
        changed = true
      end

      save_cache if changed
    end

    def fetch(url)
      uri = http_uri(url)
      return error_entry(url) unless uri

      redirects = MAX_REDIRECTS

      loop do
        result = request(uri)
        return error_entry(url) unless result

        case result[:type]
        when :redirect
          return error_entry(url) if redirects <= 0

          next_uri = result[:uri]
          return error_entry(url) unless next_uri.is_a?(URI::HTTP)

          uri = next_uri
          redirects -= 1
        when :ok
          return parse_metadata(url, result[:response], result[:body], uri)
        else
          return error_entry(url)
        end
      end
    rescue StandardError
      error_entry(url)
    end

    def render(url, entry)
      safe_url = CGI.escapeHTML(url.to_s)
      title = text(entry && entry["title"])
      description = text(entry && entry["description"])
      image = http_url(entry && entry["image"])
      site_name = text(entry && entry["site_name"])
      favicon = http_url(entry && entry["favicon"])

      if title.empty?
        return <<~HTML
          <div class="link-card link-card--fallback">
            <a class="link-card-link" href="#{safe_url}" target="_blank" rel="noopener noreferrer">
              <div class="link-card-body">
                <div class="link-card-title">#{safe_url}</div>
                <div class="link-card-meta">#{safe_url}</div>
              </div>
            </a>
          </div>
        HTML
      end

      description_html = description.empty? ? "" : %(<div class="link-card-description">#{CGI.escapeHTML(description)}</div>)
      favicon_html = favicon.empty? ? "" : %(<img class="link-card-favicon" src="#{CGI.escapeHTML(favicon)}" alt="" loading="lazy">)
      meta_text = site_name.empty? ? CGI.escapeHTML(host_of(url)) : CGI.escapeHTML(site_name)
      image_html = image.empty? ? "" : <<~HTML.chomp
        <div class="link-card-image"><img src="#{CGI.escapeHTML(image)}" alt="" loading="lazy"></div>
      HTML

      <<~HTML
        <div class="link-card">
          <a class="link-card-link" href="#{safe_url}" target="_blank" rel="noopener noreferrer">
            <div class="link-card-body">
              <div class="link-card-title">#{CGI.escapeHTML(title)}</div>
              #{description_html}
              <div class="link-card-meta">#{favicon_html}<span>#{meta_text}</span></div>
            </div>
            #{image_html}
          </a>
        </div>
      HTML
    end

    private

    def request(uri)
      Net::HTTP.start(
        uri.host,
        uri.port,
        use_ssl: uri.scheme == "https",
        open_timeout: 5,
        read_timeout: 10
      ) do |http|
        request = Net::HTTP::Get.new(uri.request_uri)
        request["User-Agent"] = USER_AGENT
        request["Accept"] = "text/html,application/xhtml+xml"
        request["Accept-Language"] = "ja,en;q=0.5"

        result = nil

        http.request(request) do |response|
          if response.is_a?(Net::HTTPRedirection)
            location = response["location"]
            next_uri = begin
              URI.join(uri.to_s, location.to_s)
            rescue URI::InvalidURIError, ArgumentError
              nil
            end
            result = { type: :redirect, uri: next_uri }
          elsif response.is_a?(Net::HTTPSuccess)
            body = +"".b
            response.read_body do |chunk|
              body << chunk if body.bytesize < MAX_BODY_BYTES
            end
            result = { type: :ok, response: response, body: body }
          else
            result = { type: :error }
          end
        end

        result
      end
    end

    def parse_metadata(url, response, body, base_uri)
      html = parse_html(response, body)
      meta = {}

      html.css("meta").each do |node|
        key = node["property"] || node["name"]
        content = node["content"]
        next if key.nil? || content.nil?

        meta[key.to_s.downcase] = content.to_s.strip
      end

      title = first_present(
        meta["og:title"],
        meta["twitter:title"],
        html.at_css("title")&.text,
        base_uri.host
      )
      description = first_present(
        meta["og:description"],
        meta["twitter:description"],
        meta["description"]
      )
      image = resolve_url(
        base_uri,
        first_present(meta["og:image"], meta["og:image:url"], meta["twitter:image"], meta["twitter:image:src"])
      )
      favicon = resolve_url(base_uri, favicon_path(html))
      site_name = first_present(meta["og:site_name"], base_uri.host)

      {
        "url" => url,
        "fetched_at" => Time.now.to_i,
        "title" => title[0, 200],
        "description" => description[0, 400],
        "image" => image,
        "favicon" => favicon,
        "site_name" => site_name[0, 100],
      }
    end

    def parse_html(response, body)
      charset = response["content-type"].to_s[/charset=["']?([^;"'\s]+)/i, 1]
      return Nokogiri::HTML.parse(body, nil, charset) if charset

      Nokogiri::HTML.parse(body)
    rescue ArgumentError
      Nokogiri::HTML.parse(body)
    end

    def favicon_path(html)
      node = html.at_css('link[rel~="icon"]') || html.at_css('link[rel="apple-touch-icon"]')
      node && node["href"]
    end

    def first_present(*values)
      values.each do |value|
        text = value.to_s.strip
        return text unless text.empty?
      end
      ""
    end

    def resolve_url(base_uri, value)
      return nil if value.nil? || value.to_s.strip.empty?

      uri = URI.join(base_uri.to_s, value.to_s.strip)
      return nil unless uri.is_a?(URI::HTTP) && uri.host

      uri.to_s
    rescue URI::InvalidURIError, ArgumentError
      nil
    end

    def http_uri(url)
      uri = URI.parse(url.to_s.strip)
      return nil unless uri.is_a?(URI::HTTP) && uri.host && !uri.host.empty?

      uri
    rescue URI::InvalidURIError
      nil
    end

    def http_url(value)
      uri = http_uri(value)
      uri ? uri.to_s : ""
    end

    def host_of(url)
      uri = http_uri(url)
      uri ? uri.host : url.to_s
    end

    def text(value)
      value.to_s.strip
    end

    def error_entry(url)
      {
        "url" => url,
        "fetched_at" => Time.now.to_i,
        "error" => true,
      }
    end
  end

  class Generator < Jekyll::Generator
    safe true
    priority :low

    def generate(site)
      urls = []
      documents = site.documents + site.pages

      documents.each do |document|
        document.content.to_s.scan(TAG_PATTERN) do |match|
          url = match.first.strip
          url = url[1..-2] if url.length >= 2 && %w[" '].include?(url[0]) && url[-1] == url[0]
          urls << url if url.start_with?("http://", "https://")
        end
      end

      LinkCard.fetch_missing(urls)
    end
  end

  class Tag < Liquid::Tag
    def initialize(tag_name, markup, tokens)
      super
      @url = markup.strip
      @url = @url[1..-2] if @url.length >= 2 && %w[" '].include?(@url[0]) && @url[-1] == @url[0]
    end

    def render(_context)
      LinkCard.render(@url, LinkCard.cache[@url])
    end
  end
end

Liquid::Template.register_tag("link_card", LinkCard::Tag)
