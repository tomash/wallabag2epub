# frozen_string_literal: true

# HTTParty-based client for the Wallabag REST API.
#
# API references:
# - https://doc.wallabag.org/developer/api/oauth/
# - https://doc.wallabag.org/developer/api/methods/
# - https://app.wallabag.it/api/doc/
#
# OAuth password and refresh flows use the same query-string style as the
# official docs (`curl` example). `Wallabag2epub::Wallabag2Epub#get_token` delegates
# to {#access_token!} (GET `/oauth/v2/token`).

require "httparty"
require "json"

module Wallabag2epub
  unless const_defined?(:WallabagApiError, false)
    class WallabagApiError < RuntimeError; end
  end

  # Thin wrapper around Wallabag HTTP endpoints. Uses HTTParty; does not
  # persist tokens — callers store `access_token` / `refresh_token` as needed.
  class WallabagApi
    include HTTParty

    DEFAULT_TIMEOUT = 60.0

    attr_reader :base_url, :client_id, :client_secret

    # @param base_url [String] Wallabag root URL, e.g. `"https://app.wallabag.it"`
    # @param client_id [String] OAuth client id from the instance
    # @param client_secret [String] OAuth client secret
    # @param username [String, nil] used by {#token_password!} when omitted
    # @param password [String, nil] used by {#token_password!} when omitted
    # @param timeout [Numeric] open/read timeout in seconds
    def initialize(
      base_url:,
      client_id:,
      client_secret:,
      username: nil,
      password: nil,
      timeout: DEFAULT_TIMEOUT
    )
      @base_url = base_url.to_s.chomp("/")
      @client_id = client_id
      @client_secret = client_secret
      @username = username
      @password = password
      @timeout = timeout
    end

    # GET `/oauth/v2/token` with `grant_type=password` (same pattern as Net::HTTP in `wallabag2epub.rb`).
    # @return [Hash] parsed JSON (includes `"access_token"`, `"refresh_token"`, etc.)
    def token_password!(username: @username, password: @password)
      raise WallabagApiError, "username and password are required for password grant" if username.to_s.empty? || password.to_s.empty?

      query = {
        "grant_type" => "password",
        "client_id" => @client_id,
        "client_secret" => @client_secret,
        "username" => username,
        "password" => password
      }
      oauth_token_request(query)
    end

    # GET `/oauth/v2/token` with `grant_type=refresh_token`.
    # @return [Hash] parsed JSON
    def token_refresh!(refresh_token)
      raise WallabagApiError, "refresh_token is required" if refresh_token.to_s.empty?

      query = {
        "grant_type" => "refresh_token",
        "client_id" => @client_id,
        "client_secret" => @client_secret,
        "refresh_token" => refresh_token
      }
      oauth_token_request(query)
    end

    # @return [String] bearer access token from {#token_password!}
    def access_token!(**)
      hash = token_password!(**)
      extract_access_token!(hash, "OAuth token")
    end

    # --- API calls (require a valid access token unless noted) ---

    # GET `/api/version.{format}` — may return a JSON string (e.g. `"2.5.2"`).
    def api_version(format: "json", access_token: nil)
      public_get("/api/version.#{format}", access_token: access_token)
    end

    # GET `/api/info.{format}`
    def api_info(format: "json", access_token: nil)
      public_get("/api/info.#{format}", access_token: access_token)
    end

    # GET `/api/user.{format}`
    def user(access_token, format: "json")
      auth_get("/api/user.#{format}", access_token)
    end

    # GET `/api/config.{format}`
    def config(access_token, format: "json")
      auth_get("/api/config.#{format}", access_token)
    end

    # GET `/api/tags.{format}`
    def tags(access_token, format: "json")
      auth_get("/api/tags.#{format}", access_token)
    end

    # GET `/api/tags.json` — same as {#tags}, but ensures the payload is a JSON array.
    def tags_list(access_token)
      data = tags(access_token)
      raise WallabagApiError, "Tags list was not a JSON array" unless data.is_a?(Array)

      data
    end

    # POST `/api/entries/{id}/tags.{format}` with form field ``tags`` (comma-separated), as Wallabag expects.
    def add_entry_tags(access_token, entry_id, tags_csv, format: "json")
      path = "/api/entries/#{entry_id}/tags.#{format}"
      auth_post_form(path, access_token, { "tags" => tags_csv.to_s })
    end

    # GET `/export/tag_entries.epub` — bundled EPUB for all entries with the given tag **slug**.
    def export_tag_entries_epub(access_token, tag_slug)
      path = "/export/tag_entries.epub"
      res = self.class.get(path, build_opts(access_token: access_token, query: { "tag" => tag_slug.to_s }, raw: true))
      raise_unless_success!(res, "export tag_entries EPUB")
      res.body.b
    end

    # DELETE `/api/tags/{id}.{format}` — remove tag by id from all entries.
    def delete_tag(access_token, id, format: "json")
      auth_delete("/api/tags/#{id}.#{format}", access_token)
    end

    # GET `/api/entries.{format}` — list entries (HAL+JSON when format is `json`).
    #
    # Default query keys match `Wallabag2epub::Wallabag2Epub#get_articles` / `_articles_list_params`.
    def entries(
      access_token,
      format: "json",
      archive: 0,
      starred: nil,
      sort: "created",
      order: "desc",
      page: 1,
      per_page: 30,
      tags: "",
      since: 0,
      **extra
    )
      q = {
        "archive" => archive,
        "sort" => sort,
        "order" => order,
        "page" => page,
        "perPage" => per_page,
        "tags" => tags,
        "since" => since
      }
      unless starred.nil?
        q["starred"] = starred ? 1 : 0
      end
      q.merge!(stringify_keys(extra))
      auth_get("/api/entries.#{format}", access_token, query: q)
    end

    # GET `/api/entries/exists.{format}`
    def entries_exists(access_token, format: "json", **query)
      auth_get("/api/entries/exists.#{format}", access_token, query: stringify_keys(query))
    end

    # GET `/api/entries/{id}.{format}`
    def entry(access_token, id, format: "json")
      auth_get("/api/entries/#{id}.#{format}", access_token)
    end

    # GET `/api/entries/{id}/export.{format}` — returns raw body (binary string).
    def export_entry(access_token, id, format: "epub")
      path = "/api/entries/#{id}/export.#{format}"
      res = raw_auth_get(path, access_token)
      raise_unless_success!(res, "export entry #{id}")
      res.body.b
    end

    # POST `/api/entries.{format}` — create entry; Wallabag expects `url` and optional fields as **query** params.
    def create_entry(access_token, url:, format: "json", **extra)
      q = stringify_keys(extra).merge("url" => url)
      auth_post("/api/entries.#{format}", access_token, query: q)
    end

    # PATCH `/api/entries/{id}.{format}` — update fields (query parameters per OpenAPI; same keys as form data in `Wallabag2Epub#set_article_as_read`).
    def patch_entry(access_token, id, fields, format: "json")
      auth_patch("/api/entries/#{id}.#{format}", access_token, query: stringify_keys(fields))
    end

    # DELETE `/api/entries/{id}.{format}`
    def delete_entry(access_token, id, format: "json", **query)
      auth_delete("/api/entries/#{id}.#{format}", access_token, query: stringify_keys(query))
    end

    # PATCH `/api/entries/{id}/reload.{format}` — reload content from origin.
    def reload_entry(access_token, id, format: "json")
      auth_patch("/api/entries/#{id}/reload.#{format}", access_token, query: {})
    end

    # GET `/api/entries/{id}/tags.{format}`
    def entry_tags(access_token, id, format: "json")
      auth_get("/api/entries/#{id}/tags.#{format}", access_token)
    end

    # GET `/api/search.{format}`
    def search(access_token, query:, page: 1, per_page: 30, format: "json", **extra)
      q = { "page" => page, "perPage" => per_page, "term" => query.to_s }.merge(stringify_keys(extra))
      auth_get("/api/search.#{format}", access_token, query: q)
    end

    # GET `/api/annotations/{entry}.{format}` — annotations for an entry (`entry` is the entry id).
    def annotations(access_token, entry_id, format: "json")
      auth_get("/api/annotations/#{entry_id}.#{format}", access_token)
    end

    # Low-level authenticated GET with merged query parameters.
    def get(access_token, path, query: {})
      auth_get(path, access_token, query: query)
    end

    private

    def oauth_token_request(query)
      res = self.class.get(
        "/oauth/v2/token",
        build_opts(query: query, auth: false)
      )
      raise_unless_success!(res, "OAuth token")
      parse_json_object!(res, "OAuth token")
    end

    def extract_access_token!(data, context)
      token = data["access_token"]
      return token if token && !token.to_s.empty?

      err = data["error"] || data["message"] || "no access_token"
      raise WallabagApiError, "#{context} response contained no access_token: #{err}"
    end

    def public_get(path, access_token: nil)
      if access_token
        auth_get(path, access_token)
      else
        res = self.class.get(path, build_opts(auth: false))
        raise_unless_success!(res, path)
        parse_json_if_json!(res, path)
      end
    end

    def auth_get(path, access_token, query: {})
      res = self.class.get(path, build_opts(access_token: access_token, query: query))
      raise_unless_success!(res, path)
      parse_json_if_json!(res, path)
    end

    def raw_auth_get(path, access_token)
      self.class.get(
        path,
        build_opts(access_token: access_token, raw: true)
      )
    end

    def auth_post(path, access_token, query: nil, body: nil)
      res = self.class.post(path, build_opts(access_token: access_token, query: query, body: body))
      raise_unless_success!(res, path)
      parse_json_if_json!(res, path)
    end

    def auth_post_form(path, access_token, form_hash)
      q = { "access_token" => access_token }
      res = self.class.post(
        path,
        base_uri: @base_url,
        timeout: @timeout,
        query: q,
        headers: {
          "Authorization" => "Bearer #{access_token}",
          "Content-Type" => "application/x-www-form-urlencoded"
        },
        body: URI.encode_www_form(stringify_keys(form_hash))
      )
      raise_unless_success!(res, path)
      parse_json_if_json!(res, path)
    end

    def auth_patch(path, access_token, query: {})
      res = self.class.patch(path, build_opts(access_token: access_token, query: query))
      raise_unless_success!(res, path)
      parse_json_if_json!(res, path)
    end

    def auth_delete(path, access_token, query: {})
      res = self.class.delete(path, build_opts(access_token: access_token, query: query))
      raise_unless_success!(res, path)
      parse_json_if_json!(res, path)
    end

    def build_opts(access_token: nil, query: nil, body: nil, auth: true, raw: false)
      h = {
        base_uri: @base_url,
        timeout: @timeout,
        headers: {}
      }

      if auth && access_token
        h[:headers]["Authorization"] = "Bearer #{access_token}"
        q = (query || {}).dup
        q["access_token"] = access_token
        h[:query] = q
      elsif query
        h[:query] = query
      end

      if body
        h[:body] = body.is_a?(String) ? body : JSON.generate(body)
        h[:headers]["Content-Type"] ||= "application/json"
      end

      unless raw
        accept = h[:headers]["Accept"]
        h[:headers]["Accept"] = accept || "application/json"
      end

      h[:format] = :plain if raw
      h
    end

    def raise_unless_success!(response, what)
      code = response.code.to_i
      return if code >= 200 && code < 300

      raise WallabagApiError, "#{what} failed: HTTP #{response.code} #{response.message}"
    end

    def parse_json_object!(response, what)
      data = parse_json!(response, what)
      raise WallabagApiError, "#{what} response was not a JSON object" unless data.is_a?(Hash)

      data
    end

    def parse_json!(response, what)
      body = response.body.to_s
      JSON.parse(body)
    rescue JSON::ParserError => e
      raise WallabagApiError, "#{what} response was not valid JSON", cause: e
    end

    def parse_json_if_json!(response, what)
      return response.body.b if plain_response?(response)

      parse_json!(response, what)
    end

    def plain_response?(response)
      ct = response.headers["content-type"].to_s.downcase
      ct.include?("octet-stream") || ct.include?("application/epub") || ct.include?("application/pdf") ||
        ct.start_with?("text/html") || ct.start_with?("text/plain") || ct.include?("application/xml")
    end

    def stringify_keys(h)
      h.each_with_object({}) { |(k, v), o| o[k.to_s] = v }
    end
  end
end
