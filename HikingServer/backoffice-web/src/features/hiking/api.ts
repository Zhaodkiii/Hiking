import http from '../../api/http';

const adminRoot = '/api/admin/v1/';

export interface Page<T> { items: T[]; next_cursor: string | null }
export interface Region { region_code: string; name: string }
export interface DestinationProfile {
  name: string;
  region_code: string;
  summary: string | null;
  aliases: string[];
  center_lat: number | null;
  center_lon: number | null;
  guide: Record<string, unknown>;
  geometry: GeoJSON.Polygon | GeoJSON.MultiPolygon | null;
  quality: 'approximate' | 'verified' | null;
  source_kind: string | null;
  source_ref: string | null;
}
export interface Destination extends DestinationProfile {
  id: string;
  status: string;
  revision: number;
  draft_revision: number;
  draft: DestinationProfile | null;
  published_route_count: number;
  review_count: number;
  updated_at: string;
  allowed_actions: string[];
  duplicate_candidates?: { id: string; name: string }[];
}
export interface RouteSummary {
  id: string;
  version_id: string;
  version_no: number;
  title: string;
  difficulty: string;
  distance_m: number;
  destination_name: string;
}
export interface BoundaryRevision {
  id: string; revision: number; published_at: string; reason: string;
  geometry: DestinationProfile['geometry'];
}
export interface PublishPreview {
  preview_id: string;
  base_revision: number;
  draft_revision: number;
  warnings: string[];
  added: RouteSummary[];
  lost: RouteSummary[];
  unchanged: RouteSummary[];
  pending: RouteSummary[];
  old_geometry: DestinationProfile['geometry'];
  new_geometry: DestinationProfile['geometry'];
}
export const statuses: Record<string, string> = {
  draft: '草稿', published: '已发布', hidden: '已隐藏', merged: '已合并', withdrawn: '已撤回',
};
export const statusColors: Record<string, string> = { published: 'green', hidden: 'orange', merged: 'purple' };
export const dateText = (value: string) => new Date(value).toLocaleString('zh-CN', { timeZone: 'Asia/Shanghai', hour12: false });
export const adminGet = <T>(path: string, params?: object) => http.get<unknown, T>(adminRoot + path, { params });
export const adminPost = <T>(path: string, data: object) => http.post<unknown, T>(adminRoot + path, data);
export const adminPatch = <T>(path: string, data: object) => http.patch<unknown, T>(adminRoot + path, data);
export const adminPut = <T>(path: string, data: object) => http.put<unknown, T>(adminRoot + path, data);
export const destinationPath = (id: string, action = '') => 'destinations/' + id + '/' + action;

export interface CatalogRoute extends RouteSummary {
  owner_id?: number;
  destination_id: string;
  status: string;
  origin: 'operator' | 'user';
  description: string;
  ascent_m: number | null;
  estimated_duration_s: number | null;
  updated_at: string;
  geometry?: GeoJSON.MultiLineString;
}
