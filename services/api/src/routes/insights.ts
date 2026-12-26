import type { FastifyInstance } from "fastify";
import type { AppInsight } from "@familyshield/shared-types";
import { requireAuth } from "../middleware/requireFamily.js";

/**
 * What a parent should know about an app. Each risk and each general alternative is a code; the Parent app has
 * the words in every language (`insightRisk…` / `insightAlternative…` in its translation files). The English
 * words here are only for apps from before the codes.
 *
 * Before you add a line: the maker's own page must show it. Checked for all apps on 26 Dec 2026 (osra#2373).
 */
export const RISKS = {
  chat: "Messages and chat",
  stranger_messages: "Messages from people your child doesn't know",
  group_chats: "Group chats",
  public_chat: "Public chat with other players",
  voice_chat: "Voice chat",
  disappearing_messages: "Messages that delete themselves",
  location_sharing: "Location sharing",
  user_content: "Content made by other users",
  comments: "Comments from other people",
  endless_videos: "Endless recommended videos",
  adult_content: "Adult content",
  open_servers: "Open servers with people your child doesn't know",
  in_app_purchases: "In-app purchases",
  random_items: "Paid random items",
  open_web: "Can open any website",
  explicit_lyrics: "Songs with explicit lyrics",
  mature_titles: "Shows and movies for adults",
} as const;

export const ALTERNATIVES = {
  parent_managed_account: "An account you manage in the same app, where available",
  parental_supervision: "The app's own parental supervision",
  invite_only_realm: "A Minecraft Realm, where only invited players can join",
  osra_web_filter: "OSRA's web filter",
  single_player_games: "Single-player games",
  kids_profile: "A Kids profile, with a PIN on the other profiles",
} as const;

type RiskCode = keyof typeof RISKS;
type AlternativeCode = keyof typeof ALTERNATIVES;

/** One curated app. `apps` are names of other apps; a name is never translated. */
interface CuratedApp {
  packageId: string;
  appName: string;
  /** The rating on the app's own App Store page (US), 26 Dec 2026. */
  ageRating: string;
  risks: RiskCode[];
  apps?: string[];
  alternatives?: AlternativeCode[];
}

const INSIGHTS: CuratedApp[] = [
  { packageId: "com.whatsapp", appName: "WhatsApp", ageRating: "13+", risks: ["stranger_messages", "group_chats"], alternatives: ["parent_managed_account"] },
  { packageId: "com.instagram.android", appName: "Instagram", ageRating: "13+", risks: ["chat", "user_content"], alternatives: ["parental_supervision"] },
  { packageId: "com.zhiliaoapp.musically", appName: "TikTok", ageRating: "13+", risks: ["endless_videos", "user_content", "comments"], apps: ["YouTube Kids"], alternatives: ["parental_supervision"] },
  { packageId: "com.snapchat.android", appName: "Snapchat", ageRating: "13+", risks: ["disappearing_messages", "location_sharing"], alternatives: ["parental_supervision"] },
  { packageId: "com.twitter.android", appName: "X (Twitter)", ageRating: "16+", risks: ["adult_content", "user_content"] },
  { packageId: "com.discord", appName: "Discord", ageRating: "13+", risks: ["stranger_messages", "open_servers", "voice_chat"], alternatives: ["parental_supervision"] },
  { packageId: "com.roblox.client", appName: "Roblox", ageRating: "13+", risks: ["chat", "user_content", "random_items"], alternatives: ["invite_only_realm"] },
  { packageId: "com.mojang.minecraftpe", appName: "Minecraft", ageRating: "9+", risks: ["open_servers", "chat"], alternatives: ["invite_only_realm"] },
  { packageId: "com.google.android.youtube", appName: "YouTube", ageRating: "13+", risks: ["endless_videos", "comments"], apps: ["YouTube Kids"], alternatives: ["parent_managed_account"] },
  { packageId: "com.android.chrome", appName: "Chrome", ageRating: "16+", risks: ["open_web"], alternatives: ["osra_web_filter"] },
  { packageId: "com.tencent.ig", appName: "PUBG Mobile", ageRating: "13+", risks: ["voice_chat", "in_app_purchases", "random_items"], alternatives: ["single_player_games"] },
  { packageId: "com.supercell.clashofclans", appName: "Clash of Clans", ageRating: "13+", risks: ["in_app_purchases", "public_chat"], alternatives: ["single_player_games"] },
  { packageId: "com.google.android.apps.maps", appName: "Google Maps", ageRating: "4+", risks: [] },
  { packageId: "com.spotify.music", appName: "Spotify", ageRating: "13+", risks: ["explicit_lyrics"], apps: ["Spotify Kids"], alternatives: ["parent_managed_account"] },
  { packageId: "com.netflix.mediaclient", appName: "Netflix", ageRating: "13+", risks: ["mature_titles"], alternatives: ["kids_profile"] },
];

function toInsight({ packageId, appName, ageRating, risks, apps = [], alternatives = [] }: CuratedApp): AppInsight {
  return {
    packageId,
    appName,
    ageRating,
    risks: risks.map((code) => RISKS[code]),
    alternatives: [...apps, ...alternatives.map((code) => ALTERNATIVES[code])],
    riskCodes: risks,
    alternativeApps: apps,
    alternativeCodes: alternatives,
  };
}

/** Serve curated app insights (feature #12): GET /v1/insights/apps?packageId=… */
export async function insightsRoutes(app: FastifyInstance) {
  app.get("/apps", { preHandler: requireAuth }, async (req, reply) => {
    const { packageId } = req.query as { packageId?: string };
    if (!packageId) return reply.code(400).send({ error: "missing_packageId" });
    const hit = INSIGHTS.find((i) => i.packageId.toLowerCase() === packageId.trim().toLowerCase());
    if (!hit) return reply.code(404).send({ error: "no_insight" });
    return toInsight(hit);
  });
}
