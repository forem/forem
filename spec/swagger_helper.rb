require "rails_helper"

# rubocop:disable Layout/LineLength

RSpec.configure do |config|
  # Specify a root folder where Swagger JSON files are generated
  # NOTE: If you're using the rswag-api to serve API descriptions, you'll need
  # to ensure that it's configured to serve Swagger from the same folder
  config.openapi_root = Rails.root.join("swagger").to_s

  # Define one or more Swagger documents and provide global metadata for each one
  # When you run the "rswag:specs:swaggerize" rake task, the complete Swagger will
  # be generated at the provided relative path under openapi_root
  # By default, the operations defined in spec files are added to the first
  # document below. You can override this behavior by adding an openapi_spec tag to the
  # the root example_group in your specs, e.g. describe "...", openapi_spec: "v2/swagger.json"
  config.openapi_specs = {
    "v1/api_v1.json" => {
      openapi: "3.0.3",
      info: {
        title: "Forem API V1",
        version: "1.0.0",
        description: "Access Forem articles, users and other resources via API.
        For a real-world example of Forem in action, check out [DEV](https://www.dev.to).
        All endpoints can be accessed with the 'api-key' header and a accept header, but
        some of them are accessible publicly without authentication. Instances that
        enable delegated access additionally accept an `Authorization: Bearer` token
        issued by their configured delegation service on every endpoint that accepts
        an api-key.

        Dates and date times, unless otherwise specified, must be in
        the [RFC 3339](https://tools.ietf.org/html/rfc3339) format."
      },
      paths: {},
      servers: [
        {
          url: "https://dev.to",
          description: "Production server"
        },
      ],
      security: [{ "api-key": [] }, { bearer_auth: [] }],
      components: {
        securitySchemes: {
          "api-key": {
            type: :apiKey,
            name: "api-key",
            in: :header,
            description: "API Key authentication.

Authentication for some endpoints, like write operations on the
Articles API require a DEV API key.

All authenticated endpoints are CORS disabled, the API key is intended for non-browser scripts.

### Getting an API key

To obtain one, please follow these steps:

  - visit https://dev.to/settings/extensions
  - in the \"DEV API Keys\" section create a new key by adding a
    description and clicking on \"Generate API Key\"

    ![obtain a DEV API Key](https://user-images.githubusercontent.com/37842/172718105-bd93664e-76e0-477d-99c4-265dda0b06c5.png)

  - You'll see the newly generated key in the same view
    ![generated DEV API Key](https://user-images.githubusercontent.com/37842/172718151-e7fe26a0-9937-42e8-96c6-333acdab9e49.png)"
          },
          bearer_auth: {
            type: :http,
            scheme: :bearer,
            bearerFormat: "JWT",
            description: "Short-lived RS256 RFC 9068 access token issued by the configured delegation service and verified against its configured JWKS. The issuer authorizes the client and requested operation before minting the token; Forem validates the token and resolves its subject and owner to a local user. An invalid token returns 401; an unavailable trust dependency with no usable cached key returns 503."
          }
        },
        parameters: {
          pageParam: {
            in: :query,
            name: :page,
            required: false,
            description: "Pagination page",
            schema: {
              type: :integer,
              format: :int32,
              minimum: 1,
              default: 1
            }
          },
          perPageParam10to1000: {
            in: :query,
            name: :per_page,
            required: false,
            description: "Page size (the number of items to return per page). \
The default maximum value can be overridden by \"API_PER_PAGE_MAX\" environment variable.",
            schema: {
              type: :integer,
              format: :int32,
              minimum: 1,
              maximum: 1000,
              default: 10
            }
          },
          perPageParam24to1000: {
            in: :query,
            name: :per_page,
            required: false,
            description: "Page size (the number of items to return per page). \
The default maximum value can be overridden by \"API_PER_PAGE_MAX\" environment variable.",
            schema: {
              type: :integer,
              format: :int32,
              minimum: 1,
              maximum: 1000,
              default: 24
            }
          },
          perPageParam30to1000: {
            in: :query,
            name: :per_page,
            required: false,
            description: "Page size (the number of items to return per page). \
The default maximum value can be overridden by \"API_PER_PAGE_MAX\" environment variable.",
            schema: {
              type: :integer,
              format: :int32,
              minimum: 1,
              maximum: 1000,
              default: 30
            }
          },
          perPageParam30to100: {
            in: :query,
            name: :per_page,
            required: false,
            description: "Page size (the number of items to return per page). \
The default maximum value can be overridden by \"API_PER_PAGE_MAX\" environment variable.",
            schema: {
              type: :integer,
              format: :int32,
              minimum: 1,
              maximum: 100,
              default: 30
            }
          },
          perPageParam80to1000: {
            in: :query,
            name: :per_page,
            required: false,
            description: "Page size (the number of items to return per page). \
The default maximum value can be overridden by \"API_PER_PAGE_MAX\" environment variable.",
            schema: {
              type: :integer,
              format: :int32,
              minimum: 1,
              maximum: 1000,
              default: 80
            }
          },
          listingCategoryParam: {
            name: :category,
            in: :query,
            description: "Using this parameter will return listings belonging to the
              requested category.",
            schema: {
              type: :string
            },
            example: "cfp"
          }
        },
        schemas: {
          ImageUrl: {
            description: "An image hosted by this Forem, usable in body_markdown or as an article's main_image",
            type: :object,
            properties: {
              url: { type: :string, format: :url }
            },
            required: %w[url]
          },
          ArticleFlareTag: {
            description: "Flare tag of the article",
            type: :object,
            properties: {
              name: { type: :string },
              bg_color_hex: { description: "Background color (hexadecimal)", type: :string, nullable: true },
              text_color_hex: { description: "Text color (hexadecimal)", type: :string, nullable: true }
            }
          },
          ArticleIndex: {
            description: "Representation of an article or post returned in a list",
            type: :object,
            properties: {
              type_of: { type: :string },
              id: { type: :integer, format: :int32 },
              title: { type: :string },
              description: { type: :string },
              cover_image: { type: :string, format: :url, nullable: true },
              readable_publish_date: { type: :string },
              social_image: { type: :string, format: :url },
              tag_list: { type: :array, items: {
                type: :string
              } },
              tags: { type: :string },
              slug: { type: :string },
              path: { type: :string, format: "path" },
              url: { type: :string, format: :url },
              canonical_url: { type: :string, format: :url },
              positive_reactions_count: { type: :integer, format: :int32 },
              public_reactions_count: { type: :integer, format: :int32 },
              created_at: { type: :string, format: "date-time" },
              edited_at: { type: :string, format: "date-time", nullable: true },
              crossposted_at: { type: :string, format: "date-time", nullable: true },
              published_at: { type: :string, format: "date-time" },
              last_comment_at: { type: :string, format: "date-time" },
              published_timestamp: { description: "Crossposting or published date time", type: :string,
                                     format: "date-time" },
              reading_time_minutes: { description: "Reading time, in minutes", type: :integer, format: :int32 },
              ai_disclosure_level: { type: :string, enum: %w[not_disclosed no_ai some_ai fully_autonomous], description: "Level of AI tooling usage disclosure" },
              ai_disclosure_label: { type: :string, description: "Human-readable label of AI disclosure" },
              user: { "$ref": "#/components/schemas/SharedUser" },
              flare_tag: { "$ref": "#/components/schemas/ArticleFlareTag" },
              organization: { "$ref": "#/components/schemas/SharedOrganization" }
            },
            required: %w[type_of id title description cover_image readable_publish_date
                         social_image tag_list tags slug path url canonical_url comments_count
                         positive_reactions_count public_reactions_count created_at edited_at
                         crossposted_at published_at last_comment_at published_timestamp user
                         reading_time_minutes]
          },
          VideoArticle: {
            description: "Representation of an Article with video",
            type: :object,
            properties: {
              type_of: { type: :string },
              id: { type: :integer, format: :int64 },
              path: { type: :string },
              cloudinary_video_url: { type: :string },
              title: { type: :string },
              user_id: { type: :integer, format: :int64 },
              video_duration_in_minutes: { type: :string },
              video_source_url: { type: :string },
              user: {
                description: "Author of the article",
                type: :object,
                properties: {
                  name: { type: :string }
                }
              }
            }
          },
          Article: {
            description: "Representation of an Article to be created/updated",
            type: :object,
            properties: {
              article: {
                type: :object,
                properties: {
                  title: { type: :string },
                  body_markdown: { type: :string },
                  published: { type: :boolean, default: false },
                  series: { type: :string, nullable: true },
                  main_image: { type: :string, nullable: true },
                  canonical_url: { type: :string, nullable: true },
                  description: { type: :string },
                  tags: { type: :array, items: { type: :string }, description: "Up to 4 tags, as an array of strings" },
                  organization_id: { type: :integer, nullable: true },
                  ai_disclosure_level: { type: :string, enum: %w[not_disclosed no_ai some_ai fully_autonomous], description: "Level of AI tooling usage disclosure" }
                }
              }
            }
          },
          Organization: {
            description: "Representation of an Organization",
            type: :object,
            properties: {
              type_of: { type: :string },
              username: { type: :string },
              name: { type: :string },
              summary: { type: :string },
              twitter_username: { type: :string },
              github_username: { type: :string },
              url: { type: :string },
              location: { type: :string },
              joined_at: { type: :string },
              tech_stack: { type: :string },
              tag_line: { type: :string, nullable: true },
              story: { type: :string, nullable: true }
            }
          },
          FollowedTag: {
            description: "Representation of a followed tag",
            type: :object,
            properties: {
              id: { description: "Tag id", type: :integer, format: :int64 },
              name: { type: :string },
              points: { type: :number, format: :float }
            },
            required: %w[id name points]
          },
          Tag: {
            description: "Representation of a tag",
            type: :object,
            properties: {
              id: { description: "Tag id", type: :integer, format: :int64 },
              name: { type: :string },
              bg_color_hex: { type: :string, nullable: true },
              text_color_hex: { type: :string, nullable: true },
              short_summary: { type: :string, nullable: true }
            }
          },
          ExtendedTag: {
            description: "Representation of a tag with its editable fields, returned when a tag is updated",
            type: :object,
            properties: {
              id: { description: "Tag id", type: :integer, format: :int64 },
              name: { type: :string },
              pretty_name: { type: :string, nullable: true },
              short_summary: { type: :string, nullable: true },
              supported: { type: :boolean },
              wiki_body_markdown: { type: :string, nullable: true },
              context_note_instructions: { type: :string, nullable: true },
              bg_color_hex: { type: :string, nullable: true },
              text_color_hex: { type: :string, nullable: true }
            },
            required: %w[id name pretty_name short_summary supported wiki_body_markdown
                         context_note_instructions bg_color_hex text_color_hex]
          },
          Page: {
            description: "Representation of a page object",
            type: :object,
            properties: {
              title: { type: :string, description: "Title of the page" },
              slug: { type: :string, description: "Used to link to this page in URLs, must be unique and URL-safe" },
              description: { type: :string, description: "For internal use, helps similar pages from one another" },
              body_markdown: { type: :string, description: "The text (in markdown) of the ad (required)",
                               nullable: true },
              body_json: { type: :string, description: "For JSON pages, the JSON body", nullable: true },
              body_html: { type: :string, nullable: true,
                           description: "Raw HTML. For embed_html organization pages, the sandboxed HTML document" },
              is_top_level_path: { type: :boolean,
                                   description: "If true, the page is available at '/{slug}' instead of '/page/{slug}', use with caution" },
              social_image: { type: :object, nullable: true },
              organization_id: {
                type: :integer, format: :int64, nullable: true,
                description: "The ID of the organization the page belongs to, if any"
              },
              event_id: {
                type: :integer, format: :int64, nullable: true,
                description: "The ID of the event the page belongs to, if any"
              },
              position: {
                type: :integer, format: :int32,
                description: "Display order position for organization pages"
              },
              show_in_navigation: {
                type: :boolean, default: true,
                description: "Whether the page appears in organization tabs. Defaults to true. Only non-Showcase organization pages can set false. Hidden pages remain public at their URL and through the API."
              },
              template: {
                type: :string, enum: Page::TEMPLATE_OPTIONS, default: "contained",
                description: "Controls what kind of layout the page is rendered in"
              }
            },
            required: %w[title slug description template]
          },
          UserEmbedPage: {
            description: "Representation of a user-owned sandboxed embed_html page",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              title: { type: :string, description: "Title of the embedded page" },
              slug: { type: :string, description: "Full scoped slug in the form '{username}/embed/{slug_suffix}'" },
              slug_suffix: { type: :string, description: "Normalized suffix segment after '{username}/embed/'" },
              description: { type: :string, description: "Short description of the embedded page" },
              template: { type: :string, enum: [Page::EMBED_HTML_TEMPLATE] },
              body_html: { type: :string, description: "Raw HTML document rendered inside a sandboxed iframe" },
              user_id: { type: :integer, format: :int64 },
              embed_url: { type: :string, format: :uri, description: "Canonical URL to pass to {% embed ... %}" },
              liquid_tag: { type: :string, description: "Ready-to-paste Liquid tag for articles" },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" }
            },
            required: %w[id title slug slug_suffix description template body_html user_id embed_url liquid_tag created_at updated_at]
          },
          PodcastEpisodeIndex: {
            description: "Representation of a podcast episode returned in a list",
            type: :object,
            properties: {
              type_of: { type: :string },
              id: { type: :integer, format: :int32 },
              class_name: { type: :string },
              path: { type: :string, format: "path" },
              title: { type: :string },
              image_url: { description: "Podcast episode image url or podcast image url", type: :string, format: :url },
              podcast: { "$ref": "#/components/schemas/SharedPodcast" }
            },
            required: %w[type_of class_name id path title image_url podcast]
          },
          ProfileImage: {
            description: "A profile image object",
            type: :object,
            properties: {
              type_of: { description: "Return profile_image", type: :string },
              image_of: { description: "Determines the type of the profile image owner (user or organization)",
                          type: :string },
              profile_image: { description: "Profile image (640x640)", type: :string },
              profile_image_90: { description: "Profile image (90x90)", type: :string }
            }
          },
          SharedUser: {
            description: "The resource creator",
            type: :object,
            properties: {
              name: { type: :string },
              username: { type: :string },
              twitter_username: { type: :string, nullable: true },
              github_username: { type: :string, nullable: true },
              website_url: { type: :string, format: :url, nullable: true },
              profile_image: { description: "Profile image (640x640)", type: :string },
              profile_image_90: { description: "Profile image (90x90)", type: :string }
            }
          },
          SharedOrganization: {
            description: "The organization the resource belongs to",
            type: :object,
            properties: {
              name: { type: :string },
              username: { type: :string },
              slug: { type: :string },
              profile_image: { description: "Profile image (640x640)", type: :string, format: :url },
              profile_image_90: { description: "Profile image (90x90)", type: :string, format: :url }
            }
          },
          User: {
            description: "The representation of a user returned in a list",
            type: :object,
            properties: {
              type_of: { type: :string },
              id: { type: :integer, format: :int64 },
              username: { type: :string },
              name: { type: :string },
              summary: { type: :string, nullable: true },
              twitter_username: { type: :string },
              github_username: { type: :string },
              website_url: { type: :string, nullable: true },
              location: { type: :string, nullable: true },
              joined_at: { type: :string },
              profile_image: { type: :string }
            }
          },
          ExtendedUser: {
            description: "The representation of a user",
            type: :object,
            properties: {
              type_of: { type: :string },
              id: { type: :integer, format: :int64 },
              username: { type: :string },
              name: { type: :string },
              summary: { type: :string, nullable: true },
              twitter_username: { type: :string },
              github_username: { type: :string },
              email: { type: :string, nullable: true, description: "Email (requires authentication and if user allows displaying email on their profile) or nil" },
              website_url: { type: :string, nullable: true },
              location: { type: :string, nullable: true },
              joined_at: { type: :string },
              profile_image: { type: :string },
              badge_ids: { type: :array,
                           items: { type: :integer },
                           description: "ids of the badges awarded to the user" }
            }
          },
          MyUser: {
            description: "The representation of a user when accessed by themselves",
            type: :object,
            properties: {
              type_of: { type: :string },
              id: { type: :integer, format: :int64 },
              username: { type: :string },
              name: { type: :string },
              summary: { type: :string, nullable: true },
              twitter_username: { type: :string },
              github_username: { type: :string },
              email: { type: :string, nullable: true, description: "Authenticated user's own email address, always returned regardless of display_email_on_profile setting" },
              website_url: { type: :string, nullable: true },
              location: { type: :string, nullable: true },
              joined_at: { type: :string },
              profile_image: { type: :string },
              badge_ids: { type: :array,
                           items: { type: :integer },
                           description: "ids of the badges awarded to the user" },
              followers_count: { type: :integer }
            }
          },
          SharedPodcast: {
            description: "The podcast that the resource belongs to",
            type: :object,
            properties: {
              title: { type: :string },
              slug: { type: :string },
              image_url: { description: "Podcast image url", type: :string, format: :url }
            }
          },
          Comment: {
            description: "A Comment on an Article or Podcast Episode",
            type: :object,
            properties: {
              type_of: { type: :string },
              id_code: { type: :string },
              created_at: { type: :string, format: "date-time" },
              image_url: { description: "Podcast image url", type: :string, format: :url },
              ai_disclosure_level: { type: :string, enum: %w[not_disclosed no_ai some_ai fully_autonomous], description: "Level of AI tooling usage disclosure" },
              ai_disclosure_label: { type: :string, description: "Human-readable label of AI disclosure" }
            }
          },
          UserInviteParam: {
            description: "User invite parameters",
            type: :object,
            properties: {
              email: { type: :string },
              name: { type: :string, nullable: true }
            }
          },
          Billboard: {
            description: "Billboard, aka Widget, ex. Display Ad",
            type: :object,
            properties: {
              id: { type: :integer, description: "The ID of the Billboard" },
              name: { type: :string, description: "For internal use, helps distinguish ads from one another" },
              body_markdown: { type: :string, description: "The text (in markdown) of the ad (required)" },
              approved: { type: :boolean, description: "Ad must be both published and approved to be in rotation" },
              published: { type: :boolean, description: "Ad must be both published and approved to be in rotation" },
              expires_at: { type: :string, format: :"date-time", nullable: true,
                            description: "Timestamp when the billboard expires. After this time, the billboard will automatically be marked as not approved." },
              organization_id: { type: :integer, description: "Identifies the organization to which the ad belongs", nullable: true },
              creator_id: { type: :integer, description: "Identifies the user who created the ad.", nullable: true },
              placement_area: { type: :string, enum: Billboard::ALLOWED_PLACEMENT_AREAS,
                                description: "Identifies which area of site layout the ad can appear in" },
              tag_list: { type: :string, description: "Tags on which this ad can be displayed (blank is all/any tags)" },
              exclude_article_ids: { type: :string,
                                     nullable: true,
                                     description: "Articles this ad should *not* appear on (blank means no articles are disallowed, and this ad can appear next to any/all articles). Comma-separated list of integer Article IDs" }, # rubocop:disable Layout/LineLength
              audience_segment_id: { type: :integer,
                                     description: "ID of an existing segment available for targeting. Draft segments are not accepted." },
              audience_segment_type: { type: :string,
                                       enum: AudienceSegment.type_ofs.keys,
                                       description: "Specifies a group of users who will see this billboard (must match audience_segment_id if both provided)" },
              target_geolocations: { type: :array,
                                     items: { type: :string },
                                     description: "Locations to show this billboard in (blank means it will be shown in all locations). Specified as a comma-separated list or array of ISO 3166-2 country and optionally region codes)" },
              display_to: { type: :string, enum: Billboard.display_tos.keys, default: "all",
                            description: "Potentially limits visitors to whom the ad is visible" },
              render_mode: { type: :string, enum: Billboard.render_modes.keys, default: "forem_markdown",
                             description: "Controls whether body_markdown is rendered as Forem Markdown or raw HTML" },
              isolate_content: { type: :boolean, default: false,
                                 description: "When true for raw billboards, wraps content in an open Shadow DOM and scoped JS sandbox" },
              type_of: { type: :string, enum: Billboard.type_ofs.keys, default: "in_house",
                         description: <<~DESCRIBE
                           Types of the billboards:
                           in_house (created by admins),
                           community (created by an entity, appears on entity's content),
                           external ( created by an entity, or a non-entity, can appear everywhere)
                         DESCRIBE
                }
            },
            required: %w[name body_markdown placement_area]
          },
          BillboardCampaign: {
            description: "Groups billboards that share delivery caps, an end date, and ideal daily impression pacing",
            type: :object,
            properties: {
              id: { type: :integer, description: "The ID of the BillboardCampaign" },
              name: { type: :string, description: "The campaign name (required)" },
              organization_id: { type: :integer, nullable: true,
                                 description: "Optional organization that owns the campaign" },
              expires_at: { type: :string, format: :"date-time", nullable: true,
                            description: "Timestamp when the campaign expires and its billboards are taken down" },
              max_impressions_count: { type: :integer,
                                       description: "Total impression cap across the campaign's billboards (0 means no cap)" },
              max_clicks_count: { type: :integer,
                                  description: "Total click cap across the campaign's billboards (0 means no cap)" },
              ideal_daily_impressions: { type: :integer,
                                         description: "Target daily impressions for automated 10-minute titration (0 disables pacing)" },
              delivery_throttle_rate: { type: :number,
                                        description: "Current automated pass-through delivery rate (0.0 to 1.0) managed by the titration worker" },
              created_at: { type: :string, format: :"date-time" },
              updated_at: { type: :string, format: :"date-time" }
            },
            required: %w[name]
          },
          Segment: {
            description: "A manually managed audience segment",
            type: "object",
            properties: {
              id: { type: :integer, description: "The ID of the segment" },
              type_of: { type: :string, enum: ["manual"], default: "manual", description: "Marks the segment as manually managed (other types are internal)" },
              name: { type: :string, nullable: true },
              review_state: { type: :string, enum: %w[legacy draft approved], description: "Drafts cannot be used for targeting. Approved segments are read-only." },
              user_count: { type: :integer, description: "The current number of users in the segment" }
            }
          },
          SegmentUserIds: {
            type: "object",
            properties: {
              user_ids: {
                type: :array,
                items: { type: :integer },
                maxItems: 10_000
              }
            }
          },
          AgentSessionIndex: {
            description: "Representation of an agent session returned in a list or after creation",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              slug: { type: :string },
              title: { type: :string },
              tool_name: { type: :string, description: "Tool that produced the session (e.g. claude_code, codex)" },
              total_messages: { type: :integer, format: :int32 },
              published: { type: :boolean },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" },
              url: { type: :string, format: :url }
            },
            required: %w[id slug title tool_name total_messages published created_at url]
          },
          AgentSessionShow: {
            description: "Full representation of an agent session including messages and curation data",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              slug: { type: :string },
              title: { type: :string },
              tool_name: { type: :string, description: "Tool that produced the session (e.g. claude_code, codex)" },
              total_messages: { type: :integer, format: :int32 },
              curated_count: { type: :integer, format: :int32, description: "Number of curated messages selected for display" },
              published: { type: :boolean },
              metadata: { type: :object, nullable: true, description: "Session metadata (tool-specific)" },
              messages: { type: :array, items: { type: :object }, description: "All normalized messages in the session" },
              slices: { type: :array, items: { type: :object }, description: "Named slices grouping message ranges" },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" },
              url: { type: :string, format: :url }
            },
            required: %w[id slug title tool_name total_messages curated_count published messages slices created_at updated_at url]
          },
          PollOption: {
            description: "A single option within a poll",
            type: :object,
            properties: {
              type_of: { type: :string, enum: ["poll_option"], description: "Resource discriminator" },
              id: { type: :integer, format: :int64 },
              markdown: { type: :string, nullable: true, description: "Option text in markdown" },
              processed_html: { type: :string, nullable: true, description: "Option text rendered as HTML" },
              position: { type: :integer, format: :int32, description: "Display order within the poll" },
              poll_votes_count: { type: :integer, format: :int32, description: "Number of votes for this option" },
              supplementary_text: { type: :string, nullable: true, description: "Additional descriptive text for the option" }
            },
            required: %w[type_of id markdown processed_html position poll_votes_count]
          },
          Poll: {
            description: "A poll (question) belonging to a survey or article",
            type: :object,
            properties: {
              type_of: { type: :string, enum: ["poll"], description: "Resource discriminator" },
              id: { type: :integer, format: :int64 },
              prompt_markdown: { type: :string, nullable: true, description: "Question text in markdown" },
              prompt_html: { type: :string, nullable: true, description: "Question text rendered as HTML" },
              poll_type_of: { type: :string, enum: Poll.type_ofs.keys, description: "Poll question type: single_choice, multiple_choice, scale, or text_input" },
              position: { type: :integer, format: :int32, description: "Display order within the survey" },
              poll_votes_count: { type: :integer, format: :int32, description: "Total number of votes across all options" },
              poll_skips_count: { type: :integer, format: :int32, description: "Number of users who skipped this poll" },
              poll_options_count: { type: :integer, format: :int32, description: "Number of options in this poll" },
              scale_min: { type: :integer, format: :int32, nullable: true, description: "Minimum value for scale polls" },
              scale_max: { type: :integer, format: :int32, nullable: true, description: "Maximum value for scale polls" },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" },
              poll_options: {
                type: :array,
                items: { "$ref": "#/components/schemas/PollOption" },
                description: "The available options for this poll"
              }
            },
            required: %w[type_of id prompt_markdown prompt_html poll_type_of position poll_votes_count poll_skips_count poll_options_count created_at updated_at poll_options]
          },
          Survey: {
            description: "Representation of a survey",
            type: :object,
            properties: {
              type_of: { type: :string, enum: ["survey"], description: "Resource discriminator" },
              id: { type: :integer, format: :int64 },
              title: { type: :string },
              slug: { type: :string },
              survey_type_of: { type: :string, enum: Survey.type_ofs.keys, description: "Survey category" },
              active: { type: :boolean, nullable: true, description: "Whether the survey is currently active" },
              draft: { type: :boolean, description: "Whether this is a private, never-launched draft" },
              display_title: { type: :boolean, description: "Whether to show the title to respondents" },
              allow_resubmission: { type: :boolean, description: "Whether users can submit multiple times" },
              daily_email_distributions: { type: :integer, format: :int32, description: "Daily email distributions count" },
              extra_email_context_paragraph: { type: :string, nullable: true, description: "Optional context paragraph for emails" },
              target_response_count: { type: :integer, format: :int32, description: "Target response count" },
              target_completion_date: { type: :string, format: "date-time", nullable: true, description: "Target completion date in the future" },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" }
            },
            required: %w[type_of id title slug survey_type_of draft display_title allow_resubmission created_at updated_at]
          },
          SurveyWithPolls: {
            description: "Representation of a survey including its polls and poll options",
            allOf: [
              { "$ref": "#/components/schemas/Survey" },
              {
                type: :object,
                properties: {
                  polls: {
                    type: :array,
                    items: { "$ref": "#/components/schemas/Poll" },
                    description: "All polls in the survey, ordered by position"
                  }
                },
                required: %w[polls]
              },
            ]
          },
          SurveyInput: {
            description: "Parameters for creating or updating a survey",
            type: :object,
            properties: {
              survey: {
                type: :object,
                properties: {
                  title: { type: :string, description: "Title of the survey" },
                  survey_type_of: { type: :string, enum: Survey.type_ofs.keys, description: "Survey category" },
                  type_of: { type: :string, enum: Survey.type_ofs.keys, description: "Survey category (alias of survey_type_of)" },
                  active: { type: :boolean, description: "Whether the survey is active. Updating a draft to active launches it." },
                  draft: {
                    type: :boolean,
                    description: "Create only. Requires survey drafts to be enabled. Keeps the new survey private and inactive."
                  },
                  display_title: { type: :boolean, description: "Whether to show the title to respondents" },
                  allow_resubmission: { type: :boolean, description: "Whether users can submit multiple times" },
                  daily_email_distributions: { type: :integer, format: :int32, description: "Daily email distributions count" },
                  extra_email_context_paragraph: { type: :string, nullable: true, description: "Optional context paragraph for emails" },
                  target_response_count: { type: :integer, format: :int32, description: "Target response count" },
                  target_completion_date: { type: :string, format: "date-time", nullable: true, description: "Target completion date in the future" },
                  polls: {
                    type: :array,
                    items: {
                      type: :object,
                      properties: {
                        id: { type: :integer, format: :int64, description: "ID of the poll to update, omit for new polls" },
                        prompt_markdown: { type: :string, description: "Question text in markdown" },
                        poll_type_of: { type: :string, enum: Poll.type_ofs.keys, description: "Poll type" },
                        type_of: { type: :string, enum: Poll.type_ofs.keys, description: "Poll type (alias of poll_type_of)" },
                        position: { type: :integer, format: :int32, description: "Display order within survey" },
                        scale_min: { type: :integer, format: :int32, description: "Minimum value for scale polls" },
                        scale_max: { type: :integer, format: :int32, description: "Maximum value for scale polls" },
                        _destroy: { type: :boolean, description: "Set to true to destroy this poll" },
                        poll_options: {
                          type: :array,
                          items: {
                            type: :object,
                            properties: {
                              id: { type: :integer, format: :int64, description: "ID of the option to update, omit for new options" },
                              markdown: { type: :string, description: "Option markdown text" },
                              supplementary_text: { type: :string, description: "Optional supplementary text" },
                              position: { type: :integer, format: :int32, description: "Display order within poll" },
                              _destroy: { type: :boolean, description: "Set to true to destroy this option" }
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            },
            required: %w[survey]
          },
          PollVote: {
            description: "Representation of a single poll vote cast by a user",
            type: :object,
            properties: {
              type_of: { type: :string, enum: ["poll_vote"], description: "Resource discriminator" },
              id: { type: :integer, format: :int64 },
              poll_id: { type: :integer, format: :int64 },
              poll_option_id: { type: :integer, format: :int64 },
              user_id: { type: :integer, format: :int64 },
              user_email: { type: :string, format: :email },
              session_start: { type: :integer, format: :int32 },
              created_at: { type: :string, format: "date-time" }
            },
            required: %w[type_of id poll_id poll_option_id user_id user_email session_start created_at]
          },
          PollTextResponse: {
            description: "Representation of a free-text response to a text-input poll",
            type: :object,
            properties: {
              type_of: { type: :string, enum: ["poll_text_response"], description: "Resource discriminator" },
              id: { type: :integer, format: :int64 },
              poll_id: { type: :integer, format: :int64 },
              user_id: { type: :integer, format: :int64 },
              user_email: { type: :string, format: :email },
              text_content: { type: :string },
              session_start: { type: :integer, format: :int32 },
              created_at: { type: :string, format: "date-time" }
            },
            required: %w[type_of id poll_id user_id user_email text_content session_start created_at]
          },
          Trend: {
            description: "Representation of a trend",
            type: :object,
            properties: {
              type_of: { type: :string },
              id: { type: :integer, format: :int64 },
              name: { type: :string },
              slug: { type: :string },
              description: { type: :string, nullable: true },
              key_questions: {
                type: :array,
                items: { type: :string }
              },
              score: { type: :number, format: :float },
              articles_count: { type: :integer, format: :int32 },
              cover_image: { type: :string, format: :url, nullable: true },
              first_observed_at: { type: :string, format: "date-time" },
              last_observed_at: { type: :string, format: "date-time" },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" }
            },
            required: %w[type_of id name slug key_questions score articles_count first_observed_at last_observed_at created_at updated_at]
          },
          Concept: {
            description: "Representation of a concept",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              name: { type: :string },
              slug: { type: :string },
              description: { type: :string, nullable: true },
              parent_id: { type: :integer, format: :int64, nullable: true },
              score: { type: :number, format: :float },
              similarity_threshold: { type: :number, format: :float, nullable: true },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" },
              daily_metrics: {
                type: :array,
                items: { "$ref": "#/components/schemas/ConceptDailyMetric" }
              },
              top_articles: {
                type: :array,
                items: {
                  type: :object,
                  properties: {
                    id: { type: :integer, format: :int64 },
                    title: { type: :string },
                    slug: { type: :string },
                    score: { type: :number, format: :float },
                    published_at: { type: :string, format: "date-time" }
                  }
                }
              }
            },
            required: %w[id name slug created_at updated_at]
          },
          ConceptDailyMetric: {
            description: "Representation of daily metrics for a concept",
            type: :object,
            properties: {
              date: { type: :string, format: :date },
              articles_count: { type: :integer },
              comments_count: { type: :integer },
              page_views: { type: :integer },
              reactions_count: { type: :integer },
              popularity_score: { type: :number, format: :float }
            },
            required: %w[date articles_count comments_count page_views reactions_count popularity_score]
          },
          RequestRedirect: {
            description: "Representation of a request redirect",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              original_url: { type: :string },
              destination_url: { type: :string },
              request_domain: { type: :string },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" }
            },
            required: %w[id original_url destination_url request_domain created_at updated_at]
          },
          Badge: {
            description: "Representation of a badge",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              title: { type: :string },
              slug: { type: :string },
              description: { type: :string },
              badge_image: {
                type: :object,
                properties: {
                  url: { type: :string }
                },
                nullable: true
              },
              credits_awarded: { type: :integer },
              allow_multiple_awards: { type: :boolean },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" }
            },
            required: %w[id title slug description created_at updated_at]
          },
          BadgeAchievement: {
            description: "Representation of a badge achievement",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              user_id: { type: :integer, format: :int64 },
              badge_id: { type: :integer, format: :int64 },
              rewarding_context_message_markdown: { type: :string, nullable: true },
              include_default_description: { type: :boolean },
              metadata: {
                type: :object,
                description: "Key/value data supplied for context",
                additionalProperties: true
              },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" }
            },
            required: %w[id user_id badge_id created_at updated_at]
          },
          RecommendedArticlesList: {
            description: "Representation of a recommended articles list",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              name: { type: :string },
              placement_area: { type: :string },
              expires_at: { type: :string, format: "date-time", nullable: true },
              user_id: { type: :integer, format: :int64 },
              article_ids: {
                type: :array,
                items: { type: :integer }
              },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" }
            },
            required: %w[id name placement_area user_id article_ids created_at updated_at]
          },
          Subforem: {
            description: "Representation of a subforem",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              domain: { type: :string },
              root: { type: :boolean },
              name: { type: :string },
              description: { type: :string },
              logo_image_url: { type: :string },
              cover_image_url: { type: :string }
            },
            required: %w[id domain root name description logo_image_url cover_image_url]
          },
          EventSummary: {
            description: "Compact event summary with hierarchy membership metadata",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              membership_id: { type: :integer, format: :int64 },
              title: { type: :string },
              event_name_slug: { type: :string },
              event_variation_slug: { type: :string },
              path: { type: :string },
              description: { type: :string, nullable: true },
              type_of: { type: :string, enum: %w[live_stream takeover other challenge meetup conference] },
              start_time: { type: :string, format: "date-time" },
              end_time: { type: :string, format: "date-time" },
              published: { type: :boolean },
              primary_stream_url: { type: :string, nullable: true },
              bg_color_hex: { type: :string, nullable: true },
              cover_image_url: { type: :string, nullable: true },
              banner_image_url: { type: :string, nullable: true },
              status: { type: :string, enum: %w[live upcoming ended] },
              position: { type: :integer },
              role: { type: :string, nullable: true },
              featured: { type: :boolean }
            },
            required: %w[id title event_name_slug event_variation_slug path type_of start_time end_time published status]
          },
          EventScheduleSummary: {
            description: "Live and upcoming sub-event schedule summary for a parent event",
            type: :object,
            properties: {
              hero_state: { type: :string, enum: %w[live upcoming past empty] },
              hero_sub_event: { "$ref": "#/components/schemas/EventSummary", nullable: true },
              live_count: { type: :integer },
              upcoming_count: { type: :integer },
              past_count: { type: :integer },
              total_count: { type: :integer }
            },
            required: %w[hero_state live_count upcoming_count past_count total_count]
          },
          EventMembership: {
            description: "Many-to-many parent/child relationship between two events",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              parent_event_id: { type: :integer, format: :int64 },
              child_event_id: { type: :integer, format: :int64 },
              position: { type: :integer },
              role: { type: :string, nullable: true },
              featured: { type: :boolean },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" },
              child_event: {
                type: :object,
                nullable: true,
                properties: {
                  id: { type: :integer, format: :int64 },
                  title: { type: :string },
                  event_name_slug: { type: :string },
                  event_variation_slug: { type: :string },
                  path: { type: :string },
                  description: { type: :string, nullable: true },
                  type_of: { type: :string, enum: %w[live_stream takeover other challenge meetup conference] },
                  start_time: { type: :string, format: "date-time" },
                  end_time: { type: :string, format: "date-time" },
                  published: { type: :boolean },
                  primary_stream_url: { type: :string, nullable: true },
                  bg_color_hex: { type: :string, nullable: true },
                  cover_image_url: { type: :string, nullable: true },
                  banner_image_url: { type: :string, nullable: true },
                  status: { type: :string, enum: %w[live upcoming ended] }
                }
              }
            },
            required: %w[id parent_event_id child_event_id position featured created_at updated_at]
          },
          EventMembershipInput: {
            description: "Parameters to attach or update a sub-event membership",
            type: :object,
            properties: {
              event_membership: {
                type: :object,
                properties: {
                  child_event_id: { type: :integer, format: :int64 },
                  position: {
                    type: :integer,
                    minimum: 0,
                    maximum: 2_147_483_647,
                    description: "Ordering index within the parent event. On POST, omitting position appends after existing sub-events; on PATCH, omitting position preserves the existing order."
                  },
                  role: { type: :string, nullable: true, maxLength: 64 },
                  featured: { type: :boolean, default: false }
                }
              }
            },
            required: %w[event_membership]
          },
          EventMembershipsResponse: {
            description: "Full hierarchy and categorized sub-event schedule for an event",
            type: :object,
            properties: {
              event_id: { type: :integer, format: :int64 },
              hero_state: { type: :string, enum: %w[live upcoming past empty] },
              hero_sub_event: { "$ref": "#/components/schemas/EventSummary", nullable: true },
              live_sub_events: { type: :array, items: { "$ref": "#/components/schemas/EventSummary" } },
              upcoming_sub_events: { type: :array, items: { "$ref": "#/components/schemas/EventSummary" } },
              past_sub_events: { type: :array, items: { "$ref": "#/components/schemas/EventSummary" } },
              sub_events: { type: :array, items: { "$ref": "#/components/schemas/EventSummary" } },
              parent_events: { type: :array, items: { "$ref": "#/components/schemas/EventSummary" } }
            },
            required: %w[event_id hero_state live_sub_events upcoming_sub_events past_sub_events sub_events parent_events]
          },
          Event: {
            description: "Representation of an event",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              title: { type: :string },
              event_name_slug: { type: :string },
              event_variation_slug: { type: :string },
              description: { type: :string, nullable: true },
              body_markdown: {
                type: :string,
                nullable: true,
                description: "Markdown page body; included on single-event responses for Event administrators."
              },
              full_details: { type: :string, nullable: true, description: "Full text dump of all event details, intended for agent and API consumption." },
              type_of: { type: :string, enum: %w[live_stream takeover other challenge meetup conference] },
              start_time: { type: :string, format: "date-time" },
              end_time: { type: :string, format: "date-time" },
              published: { type: :boolean },
              elevated: { type: :boolean },
              priority_elevation: { type: :boolean },
              allow_articles: { type: :boolean },
              primary_stream_url: { type: :string, nullable: true },
              bg_color_hex: { type: :string, nullable: true },
              banner_image_url: { type: :string, nullable: true, description: "Wide page banner image URL (1600x320, 5:1)." },
              social_image_url: { type: :string, nullable: true, description: "Social sharing (og:image) and event card image URL (1200x630, 1.91:1)." },
              broadcast_config: { type: :string, enum: %w[no_broadcast tagged_broadcast global_broadcast] },
              manual_broadcast_end: { type: :boolean },
              broadcast_ended_at: { type: :string, format: "date-time", nullable: true },
              user_id: { type: :integer, format: :int64, nullable: true },
              organization_id: { type: :integer, format: :int64, nullable: true },
              page_id: { type: :integer, format: :int64, nullable: true },
              delegate_to_page: { type: :boolean },
              data: { type: :object, nullable: true },
              tags_array: { type: :array, items: { type: :string } },
              cached_tag_list: { type: :string, nullable: true },
              parent_event_ids: { type: :array, items: { type: :integer, format: :int64 } },
              sub_event_ids: { type: :array, items: { type: :integer, format: :int64 } },
              parent_events: { type: :array, items: { "$ref": "#/components/schemas/EventSummary" } },
              sub_events: { type: :array, items: { "$ref": "#/components/schemas/EventSummary" } },
              schedule: { "$ref": "#/components/schemas/EventScheduleSummary" },
              speakers: {
                type: :array,
                description: "Ordered event speakers; included on single-event responses.",
                items: {
                  type: :object,
                  properties: {
                    id: { type: :integer, format: :int64 },
                    display_name: { type: :string },
                    role: { type: :string, nullable: true },
                    position: { type: :integer },
                    status: { type: :string, enum: %w[unclaimed suggested claimed] },
                    user_id: { type: :integer, format: :int64, nullable: true },
                    match_confidence: { type: :number, nullable: true },
                    source_speaker_key: { type: :string, nullable: true },
                    user: {
                      type: :object,
                      nullable: true,
                      properties: {
                        id: { type: :integer, format: :int64 },
                        name: { type: :string },
                        username: { type: :string },
                        profile_image_90: { type: :string, nullable: true }
                      }
                    }
                  },
                  required: %w[id display_name position status]
                }
              },
              pages_count: { type: :integer },
              billboards_count: { type: :integer },
              tagged_articles_count: { type: :integer },
              signups_count: { type: :integer },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" }
            },
            required: %w[id title event_name_slug event_variation_slug type_of start_time end_time published created_at updated_at]
          },
          EventInput: {
            description: "Representation of an Event to be created/updated",
            type: :object,
            properties: {
              event: {
                type: :object,
                properties: {
                  title: { type: :string },
                  event_name_slug: { type: :string },
                  event_variation_slug: { type: :string },
                  description: { type: :string, nullable: true },
                  body_markdown: { type: :string, nullable: true },
                  full_details: { type: :string, nullable: true, description: "Full text dump of all event details." },
                  primary_stream_url: { type: :string, nullable: true },
                  published: { type: :boolean, default: false },
                  elevated: { type: :boolean, default: false },
                  priority_elevation: {
                    type: :boolean,
                    default: false,
                    description: "Prioritize this event first (chronologically) in the elevated homepage sidebar section. Setting this to true also marks the event as elevated."
                  },
                  allow_articles: { type: :boolean, default: false },
                  broadcast_config: { type: :string, enum: %w[no_broadcast tagged_broadcast global_broadcast] },
                  manual_broadcast_end: { type: :boolean, default: false },
                  page_id: { type: :integer, format: :int64, nullable: true },
                  delegate_to_page: { type: :boolean, default: false },
                  bg_color_hex: { type: :string, nullable: true },
                  start_time: { type: :string, format: "date-time" },
                  end_time: { type: :string, format: "date-time" },
                  type_of: { type: :string, enum: %w[live_stream takeover other challenge meetup conference] },
                  organization_id: { type: :integer, nullable: true },
                  cover_image: {
                    type: :string,
                    format: :binary,
                    nullable: true,
                    description: "Social sharing (og:image) and event card image upload (1200x630, 1.91:1; multipart/form-data)."
                  },
                  remove_cover_image: { type: :boolean },
                  banner_image: {
                    type: :string,
                    format: :binary,
                    nullable: true,
                    description: "Wide page banner image upload (1600x320, 5:1; multipart/form-data)."
                  },
                  remove_banner_image: { type: :boolean },
                  tag_list: { type: :string, nullable: true },
                  parent_event_ids: {
                    type: :array,
                    items: { type: :integer, format: :int64, minimum: 1, maximum: 9_223_372_036_854_775_807 }
                  },
                  sub_event_ids: {
                    type: :array,
                    items: { type: :integer, format: :int64, minimum: 1, maximum: 9_223_372_036_854_775_807 }
                  },
                  sub_event_memberships: {
                    type: :array,
                    description: "Replacement sub-event memberships. Omit to leave memberships unchanged; pass [] to clear.",
                    items: {
                      type: :object,
                      properties: {
                        child_event_id: { type: :integer, format: :int64, minimum: 1, maximum: 9_223_372_036_854_775_807 },
                        position: { type: :integer, minimum: 0, maximum: 2_147_483_647 },
                        role: { type: :string, nullable: true },
                        featured: { type: :boolean }
                      },
                      required: %w[child_event_id]
                    }
                  },
                  speakers: {
                    type: :array,
                    description: "Optional ordered speaker records synced atomically (max 25). Omit to leave existing speakers unchanged; pass [] to clear.",
                    items: {
                      type: :object,
                      properties: {
                        display_name: { type: :string },
                        user_id: { type: :integer, format: :int64, nullable: true },
                        role: { type: :string, nullable: true },
                        position: { type: :integer },
                        status: { type: :string, enum: %w[unclaimed suggested claimed] },
                        match_confidence: { type: :number, nullable: true },
                        source_speaker_key: { type: :string, nullable: true }
                      },
                      required: %w[display_name]
                    }
                  },
                  data: { type: :object, nullable: true }
                },
                required: %w[title event_name_slug event_variation_slug start_time end_time]
              }
            },
            required: %w[event]
          },
          EventSignupUser: {
            description: "Public profile summary for a user who signed up for an event",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              name: { type: :string, nullable: true },
              username: { type: :string },
              profile_image: { type: :string, nullable: true }
            },
            required: %w[id username]
          },
          EventSignup: {
            description: "An individual event signup record",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              user_id: { type: :integer, format: :int64 },
              created_at: { type: :string, format: "date-time" },
              notified_1_day_before: { type: :boolean },
              notified_1_hour_before: { type: :boolean },
              user: { "$ref": "#/components/schemas/EventSignupUser", nullable: true }
            },
            required: %w[id user_id created_at notified_1_day_before notified_1_hour_before]
          },
          EventSignupsResponse: {
            description: "Paginated list of event signups",
            type: :object,
            properties: {
              event_id: { type: :integer, format: :int64 },
              total_count: { type: :integer },
              page: { type: :integer },
              per_page: { type: :integer },
              signups: { type: :array, items: { "$ref": "#/components/schemas/EventSignup" } }
            },
            required: %w[event_id total_count page per_page signups]
          },
          EventBillboard: {
            description: "Broadcast billboard generated for an event",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              event_id: { type: :integer, format: :int64 },
              name: { type: :string },
              placement_area: { type: :string },
              approved: { type: :boolean },
              published: { type: :boolean },
              render_mode: { type: :string },
              isolate_content: { type: :boolean },
              template: { type: :string, nullable: true },
              special_behavior: { type: :string, nullable: true },
              processed_html: { type: :string, nullable: true },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" }
            },
            required: %w[id event_id name placement_area approved published created_at updated_at]
          },
          EventPage: {
            description: "Custom markdown, showcase (readme), or sandboxed embed_html page owned by an event",
            type: :object,
            properties: {
              id: { type: :integer, format: :int64 },
              title: { type: :string },
              slug: { type: :string },
              slug_suffix: { type: :string },
              path: { type: :string },
              description: { type: :string },
              body_markdown: { type: :string, nullable: true },
              body_html: { type: :string, nullable: true },
              processed_html: { type: :string, nullable: true },
              template: { type: :string, enum: Page::TEMPLATE_OPTIONS },
              event_id: { type: :integer, format: :int64 },
              position: { type: :integer },
              show_in_navigation: { type: :boolean },
              is_showcase: { type: :boolean },
              is_embed: { type: :boolean },
              embed_url: { type: :string, nullable: true }
            },
            required: %w[id title slug slug_suffix path description template event_id position show_in_navigation is_showcase is_embed]
          },
          EventPageInput: {
            description: "Parameters to create or update an event page",
            type: :object,
            properties: {
              page: {
                type: :object,
                properties: {
                  title: { type: :string },
                  slug_suffix: { type: :string },
                  description: { type: :string },
                  body_markdown: { type: :string },
                  body_html: { type: :string },
                  show_in_navigation: { type: :boolean },
                  position: { type: :integer },
                  template: { type: :string, enum: %w[full_within_layout embed_html] }
                }
              }
            }
          },
          ArticleNotice: {
            type: :object,
            properties: {
              type_of: { type: :string, enum: ["article_notice"] },
              id: { type: :integer, format: :int64 },
              article_id: { type: :integer, format: :int64 },
              owner_type: { type: :string, enum: %w[site organization user] },
              owner_id: { type: :integer, format: :int64, nullable: true },
              owner_name: { type: :string },
              placement: { type: :string, enum: %w[body discussion] },
              body_markdown: { type: :string, maxLength: 300 },
              processed_html: { type: :string },
              created_at: { type: :string, format: "date-time" },
              updated_at: { type: :string, format: "date-time" }
            },
            required: %w[
              type_of id article_id owner_type owner_id owner_name
              placement body_markdown processed_html created_at updated_at
            ]
          },
          ArticleNoticeInput: {
            type: :object,
            properties: {
              article_notice: {
                type: :object,
                properties: {
                  body_markdown: {
                    type: :string,
                    maxLength: 300,
                    description: "Notice content in Markdown (up to 300 characters; links, emphasis, inline code, and lists allowed; images and embeds are forbidden)."
                  },
                  placement: {
                    type: :string,
                    enum: %w[body discussion],
                    description: "Where the notice renders: 'body' (before post body) or 'discussion' (above comment box)."
                  }
                },
                required: %w[body_markdown placement]
              }
            },
            required: %w[article_notice]
          }
        }
      }
    }
  }

  # Specify the format of the output Swagger file when running "rswag:specs:swaggerize".
  # The openapi_specs configuration option has the filename including format in
  # the key, this may want to be changed to avoid putting yaml in json files.
  # Defaults to json. Accepts ":json" and ":yaml".
  config.openapi_format = :json
end

# Convenience method for creating an example section for a response section
module Rswag
  module Specs
    module ExampleGroupHelpers
      def add_examples
        after do |example|
          # No metadata to generate for empty responses like 201 and 204.
          next unless respond_to?(:response) && response&.body.present?

          # Generate the examples for the API docs.
          example.metadata[:response][:content] = {
            "application/json" => {
              example: JSON.parse(response.body, symbolize_names: true)
            }
          }
        end
      end
    end
  end
end

# rubocop:enable Layout/LineLength
