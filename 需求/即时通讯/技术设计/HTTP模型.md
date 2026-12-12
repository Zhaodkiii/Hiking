# HTTP 模型字典

[清单](接口清单.md) · [约束原文](契约/openapi.json)。必填且可空的字段在没有值时仍需传 null。通用业务规则见 03。

## ErrorData

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| request_id | string | 否 |
| retry_after | integer | 否 |
| remaining | integer | 否 |
| current_revision | integer | 否 |
| reason | string | 否 |
| fields | object | 否 |

## Error

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| code | integer | 是 |
| msg | string | 是 |
| data | ErrorData 或 null | 是 |

## Ack

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| ok | boolean | 是 |
| revision | integer | 否 |

## Point

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| lon | number ≤ 180 | 是 |
| lat | number ≤ 90 | 是 |

## Author

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| id | uuid | 是 |
| name | string | 是 |
| avatar_url | uri 或 null | 否 |
| avatar_expires_at | date-time | 否 |

## Place

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| id | uuid | 是 |
| name | string | 是 |
| point | Point | 是 |

## Topic

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| id | uuid | 是 |
| name | string | 是 |

## Reply

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| id | uuid | 是 |
| available | boolean | 是 |
| excerpt | string | 否 |

## Location

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| level | destination / area | 是 |
| label | string | 是 |

## Pin

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| source | gps / manual | 是 |
| point | Point | 是 |
| label | string | 是 |
| sampled_at | date-time | 是 |
| route_version_id | uuid | 是 |

## Attachment

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| id | uuid | 是 |
| source | album / camera | 是 |
| width | integer | 是 |
| height | integer | 是 |

## Sticker

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| pack_id | uuid | 是 |
| sticker_id | uuid | 是 |
| asset_version | integer | 是 |
| alt | string | 是 |

## Reaction

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| key | string | 是 |
| count | integer | 是 |
| mine | boolean | 是 |

## Message

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| id | uuid | 是 |
| room_id | uuid | 是 |
| version | integer | 是 |
| publish_seq | string | 是 |
| author | Author 或 null | 是 |
| mine | boolean | 是 |
| client_message_id | uuid | 否 |
| kind | string | 是 |
| schema_version | integer | 是 |
| body | string | 否 |
| topic | Topic 或 null | 否 |
| identity | onsite / offsite / unknown | 否 |
| location | Location 或 null | 否 |
| pin | Pin 或 null | 否 |
| media | Attachment | 否 |
| reply_to | Reply | 否 |
| sticker | Sticker | 否 |
| reactions | Reaction[] | 否 |
| submitted_at | date-time | 是 |
| published_at | date-time | 是 |
| observed_at | date-time 或 null | 否 |
| expires_at | date-time | 是 |

## PresenceInput

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| identity | onsite / offsite / unknown | 是 |
| boundary_revision | integer | 否 |
| sampled_at | date-time | 否 |
| consent_version | integer | 否 |

## LocationInput

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| state | attached / omitted / denied / unavailable | 是 |
| preview_id | string | 否 |

## Send

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| client_message_id | uuid | 是 |
| kind | text / image / image_text / team_pin / sticker | 是 |
| entry_kind | ask / general | 否 |
| body | string | 否 |
| media_id | uuid | 否 |
| pin | Pin | 否 |
| sticker | Sticker | 否 |
| reply_to_id | uuid | 否 |
| topic_place_id | uuid | 否 |
| presence_snapshot | PresenceInput | 否 |
| location | LocationInput | 否 |
| observed_at | date-time | 否 |

## Receipt

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| client_message_id | uuid | 是 |
| message_id | uuid | 是 |
| state | pending / published / rejected / withdrawn / hidden / expired | 是 |
| version | integer | 是 |
| submitted_at | date-time | 是 |
| phase | string | 否 |
| publish_seq | string | 否 |
| published_at | date-time | 否 |
| reason_code | string | 否 |
| remaining | integer | 否 |
| message | Message | 否 |

## History

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | Message[] | 是 |
| next_cursor | string 或 null | 是 |
| watermark | string | 是 |
| visibility_revision | integer | 是 |
| server_time | date-time | 是 |

## Context

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | Message[] | 是 |
| anchor_id | uuid | 是 |
| before_cursor | string 或 null | 是 |
| after_cursor | string 或 null | 是 |
| watermark | string | 是 |
| visibility_revision | integer | 是 |

## Event

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| seq | string | 是 |
| kind | string | 是 |
| subject_id | uuid | 是 |
| version | integer | 是 |
| message | Message | 否 |

## Events

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| events | Event[] | 是 |
| scanned_through | string | 是 |
| watermark | string | 是 |
| has_more | boolean | 是 |
| visibility_revision | integer | 是 |

## Area

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| id | string | 是 |
| name | string | 是 |
| range | string | 是 |
| center | Point | 是 |

## Distribution

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| status | available / insufficient / unavailable / disabled | 是 |
| scope | string | 是 |
| batch | string | 是 |
| as_of | date-time | 是 |
| valid_until | date-time | 是 |
| range | string | 否 |
| areas | Area[] | 是 |

## Preview

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| latest_visible_message | string | 否 |
| published_at | date-time | 否 |
| unread | integer | 是 |
| presence_range | string | 否 |
| as_of | date-time | 否 |
| valid_until | date-time | 否 |

## Discovery

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| room_id | uuid | 是 |
| destination_id | uuid | 是 |
| title | string | 是 |
| region | string | 是 |
| state | string | 是 |
| boundary_revision | integer | 否 |
| match | string | 是 |
| preview | Preview | 否 |

## DiscoveryPage

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | Discovery[] | 是 |
| next_cursor | string 或 null | 是 |
| server_time | date-time | 是 |

## Peer

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| contact_id | uuid | 是 |
| author | Author | 是 |
| relationship | string | 是 |
| remaining | integer 或 null | 是 |
| reserved | integer | 是 |
| can_send | boolean | 是 |
| reason | string | 否 |

## PlanInfo

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| plan_id | uuid | 是 |
| route_version_id | uuid 或 null | 是 |
| membership_epoch | integer | 是 |
| members | Author[] | 是 |

## Room

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| room_id | uuid | 是 |
| title | string | 是 |
| type | destination / team / direct | 是 |
| state | open / read_only / closed / archived | 是 |
| revision | integer | 是 |
| timezone | string | 是 |
| capabilities | string[] | 是 |
| visibility_revision | integer | 是 |
| server_time | date-time | 是 |
| destination_id | uuid | 否 |
| boundary_revision | integer | 否 |
| places | Place[] | 否 |
| team | PlanInfo | 否 |
| peer | Peer | 否 |

## Thread

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| room_id | uuid | 是 |
| type | destination / team / direct | 是 |
| title | string | 是 |
| folder | main / requests | 是 |
| preview | string 或 null | 是 |
| latest_at | date-time 或 null | 是 |
| unread | integer | 是 |
| pinned | boolean | 是 |
| muted | boolean | 是 |
| followed | boolean | 是 |
| last_read_seq | string | 是 |
| visibility_revision | integer | 是 |
| revision | integer | 是 |

## Inbox

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | Thread[] | 是 |
| next_cursor | string 或 null | 是 |
| server_time | date-time | 是 |
| badge | integer | 是 |

## Ticket

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| ticket | string | 是 |
| expires_at | date-time | 是 |
| socket_path | string | 是 |

## Upload

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| method | string | 是 |
| url | uri | 是 |
| headers | object | 是 |
| expires_at | date-time | 是 |
| max_bytes | integer | 是 |

## Media

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| media_id | uuid | 是 |
| state | allocated / uploaded / processing / ready / rejected / cancelled / expired | 是 |
| phase | string | 是 |
| retryable | boolean | 是 |
| upload | Upload | 否 |
| reason_code | string | 否 |
| message_id | uuid | 否 |

## Link

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| media_id | uuid | 是 |
| variant | thumb / display | 是 |
| available | boolean | 是 |
| url | uri | 否 |
| expires_at | date-time | 否 |

## Links

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | Link[] | 是 |

## Session

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| session_id | uuid | 是 |
| generation | integer | 是 |
| lease_until | date-time | 是 |
| interval_seconds | integer | 是 |

## Accepted

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| accepted | boolean | 是 |
| expires_at | date-time | 是 |
| lease_until | date-time | 是 |

## LocPreview

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| level | area / destination | 是 |
| label | string | 是 |
| preview_id | string | 是 |
| expires_at | date-time | 是 |

## Avatar

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| session_id | uuid | 是 |
| author | Author | 是 |
| area_key | string | 是 |
| label | string | 是 |
| center | Point | 是 |
| sampled_at | date-time | 是 |
| expires_at | date-time | 是 |

## Avatars

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | Avatar[] | 是 |
| revision | integer | 是 |
| server_time | date-time | 是 |

## TeamPoint

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| session_id | uuid | 是 |
| author | Author | 是 |
| point | Point | 是 |
| sampled_at | date-time | 是 |
| expires_at | date-time | 是 |
| accuracy_m | number | 是 |
| heading_deg | number | 否 |
| progress | number | 否 |
| stationary | boolean | 否 |

## Positions

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | TeamPoint[] | 是 |
| member_revision | integer | 是 |
| server_time | date-time | 是 |

## CleanupPreview

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| scope | string | 是 |
| count | integer | 是 |
| cutoff | date-time | 是 |
| confirmation_token | string | 是 |

## Cleanup

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| job_id | uuid | 是 |
| state | string | 是 |
| affected_count | integer | 是 |
| completed_at | date-time | 否 |

## Card

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| author | Author | 是 |
| contact_token | string | 是 |
| expires_at | date-time | 是 |
| actions | string[] | 是 |

## Friend

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| contact_id | uuid | 是 |
| name | string | 是 |
| avatar_url | uri | 否 |

## FriendPage

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | Friend[] | 是 |
| next_cursor | string 或 null | 是 |
| server_time | date-time | 是 |

## Request

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| request_id | uuid | 是 |
| direction | incoming / outgoing | 是 |
| name | string | 是 |
| state | string | 是 |
| revision | integer | 是 |
| expires_at | date-time | 是 |

## RequestPage

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | Request[] | 是 |
| next_cursor | string 或 null | 是 |
| server_time | date-time | 是 |

## Relation

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| id | uuid | 是 |
| name | string | 是 |
| visibility_revision | integer | 是 |

## RelationPage

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | Relation[] | 是 |
| next_cursor | string 或 null | 是 |
| server_time | date-time | 是 |

## Prefs

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| allow_stranger_dm | boolean | 是 |
| allow_requests | boolean | 是 |
| revision | integer | 是 |

## Case

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| case_id | uuid | 是 |
| state | string | 是 |
| category | string | 是 |
| created_at | date-time | 是 |
| conclusion | string | 否 |

## CasePage

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | Case[] | 是 |
| next_cursor | string 或 null | 是 |
| server_time | date-time | 是 |

## AdminCase

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| case_id | uuid | 是 |
| state | string | 是 |
| category | string | 是 |
| revision | integer | 是 |
| assignee_id | uuid | 否 |
| target_id | uuid | 是 |
| created_at | date-time | 是 |

## AdminCasePage

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | AdminCase[] | 是 |
| next_cursor | string 或 null | 是 |
| server_time | date-time | 是 |

## Audit

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| id | uuid | 是 |
| actor_id | uuid | 是 |
| action | string | 是 |
| subject_id | uuid | 是 |
| reason | string | 是 |
| created_at | date-time | 是 |
| request_id | string | 是 |

## AuditPage

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | Audit[] | 是 |
| next_cursor | string 或 null | 是 |
| server_time | date-time | 是 |

## AdminRoom

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| room_id | uuid | 是 |
| destination_id | uuid | 是 |
| title | string | 是 |
| state | string | 是 |
| revision | integer | 是 |
| image_enabled | boolean | 是 |
| presence_enabled | boolean | 是 |
| avatar_enabled | boolean | 是 |

## AdminRoomPage

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| items | AdminRoom[] | 是 |
| next_cursor | string 或 null | 是 |
| server_time | date-time | 是 |

## ChangePreview

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| token | string | 是 |
| expires_at | date-time | 是 |
| affected_count | integer | 是 |
| revision | integer | 是 |

## Restriction

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| id | uuid | 是 |
| scope | string | 是 |
| revision | integer | 是 |
| state | string | 是 |
| ends_at | date-time | 否 |

## AdminPlace

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| id | uuid | 是 |
| name | string | 是 |
| point | Point | 是 |
| enabled | boolean | 是 |
| revision | integer | 是 |

## DirectInput

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| contact_id | uuid | 否 |
| contact_token | string | 否 |

## SetThreadBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| read_through | string | 否 |
| muted | boolean | 否 |
| pinned | boolean | 否 |
| followed | boolean | 否 |
| hide | boolean | 否 |

## TicketBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| room_id | uuid | 否 |

## AllocateMediaBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| client_media_id | uuid | 是 |
| mime | string | 是 |
| bytes | integer ≤ 8388608 | 是 |
| sha256 | string | 是 |
| source | album / camera | 是 |

## CompleteMediaBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| checksum | string | 是 |
| upload_receipt | string | 否 |

## GetLinkBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| variant | thumb / display | 是 |

## BatchLinksBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| media_ids | uuid[] | 是 |

## PreviewLocationBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| area_key | string | 是 |
| sampled_at | date-time | 是 |
| boundary_revision | integer | 是 |
| accuracy_band | string | 是 |

## AnonymousStartBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| client_session_id | uuid | 是 |
| takeover | boolean | 是 |
| policy_version | integer | 是 |
| room_id | uuid | 是 |
| boundary_revision | integer | 是 |

## AnonymousUpdateBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| generation | integer | 是 |
| seq | string | 是 |
| sampled_at | date-time | 是 |
| area_key | string | 是 |
| boundary_revision | integer | 是 |
| accuracy_band | string | 是 |

## AvatarStartBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| client_session_id | uuid | 是 |
| takeover | boolean | 是 |
| policy_version | integer | 是 |
| boundary_revision | integer | 是 |
| duration_minutes | 15 / 30 / 60 | 是 |

## AvatarUpdateBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| generation | integer | 是 |
| seq | string | 是 |
| sampled_at | date-time | 是 |
| area_key | string | 是 |
| boundary_revision | integer | 是 |
| accuracy_band | string | 是 |

## TeamStartBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| client_session_id | uuid | 是 |
| takeover | boolean | 是 |
| policy_version | integer | 是 |
| member_revision | integer | 是 |
| itinerary_revision | integer | 是 |

## TeamUpdateBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| generation | integer | 是 |
| seq | string | 是 |
| sampled_at | date-time | 是 |
| member_revision | integer | 是 |
| point | Point | 是 |
| accuracy_m | number | 是 |
| heading_deg | number | 否 |
| progress | number | 否 |
| stationary | boolean | 否 |

## StartCleanupBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| confirmation_token | string | 是 |
| client_request_id | uuid | 是 |

## RequestFriendBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| contact_token | string | 是 |
| client_request_id | uuid | 是 |

## ResolveFriendBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| action | accept / reject / ignore / cancel | 是 |
| expected_revision | integer | 是 |

## CreateBlocksBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| room_id | uuid | 是 |
| public_author_id | uuid | 是 |

## CreateDeniesBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| contact_token | string | 是 |

## UpdatePrefsBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| allow_stranger_dm | boolean | 是 |
| allow_requests | boolean | 是 |
| expected_revision | integer | 是 |

## ReportBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| category | string | 是 |
| detail | string | 否 |
| client_request_id | uuid | 是 |

## AppealBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| case_id | uuid | 是 |
| reason | string | 是 |

## ConfigureBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| expected_revision | integer | 是 |
| request_id | uuid | 是 |
| reason | string | 是 |
| image_enabled | boolean | 否 |
| presence_enabled | boolean | 否 |
| avatar_enabled | boolean | 否 |
| state | read_only / closed | 否 |

## PreviewRoomBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| expected_revision | integer | 是 |
| request_id | uuid | 是 |
| reason | string | 是 |
| action | string | 是 |

## ResumeBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| expected_revision | integer | 是 |
| request_id | uuid | 是 |
| reason | string | 是 |
| token | string | 是 |

## PlaceCreateBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| expected_revision | integer | 是 |
| request_id | uuid | 是 |
| reason | string | 是 |
| name | string | 是 |
| point | Point | 是 |

## PlaceUpdateBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| expected_revision | integer | 是 |
| request_id | uuid | 是 |
| reason | string | 是 |
| name | string | 否 |
| point | Point | 否 |
| enabled | boolean | 否 |

## ClaimBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| expected_revision | integer | 是 |
| request_id | uuid | 是 |
| reason | string | 是 |

## ResolveBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| expected_revision | integer | 是 |
| request_id | uuid | 是 |
| reason | string | 是 |
| action | string | 是 |

## RestrictBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| expected_revision | integer | 是 |
| request_id | uuid | 是 |
| reason | string | 是 |
| case_id | uuid | 是 |
| scope | string | 是 |
| ends_at | date-time | 否 |

## RevokeBody

| JSON 字段 | 类型或枚举 | 必填 |
|---|---|---|
| expected_revision | integer | 是 |
| request_id | uuid | 是 |
| reason | string | 是 |
