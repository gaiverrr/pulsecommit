import { HealthAgentAvatar, PulseBotAvatar } from "./Avatars";
import { APP_CLOCK, DEMO_WORKOUT, WORKOUT_FACTS, WORKOUT_REPLY } from "./demo";
import { SCREEN } from "./layout";
import { ReplyText } from "./ReplyText";
import { StatusBar } from "./StatusBar";
import { color, font } from "./theme";

const MARGIN = 48;

const Header: React.FC = () => (
  <div
    style={{
      position: "absolute",
      left: 0,
      top: 160,
      width: SCREEN.width,
      height: 200,
      display: "flex",
      alignItems: "center",
      gap: 34,
      padding: `0 ${MARGIN + 8}px`,
      boxSizing: "border-box",
      borderBottom: `3px solid ${color.divider}`,
      fontFamily: font.ui,
    }}
  >
    <span style={{ color: color.muted, fontSize: 84, lineHeight: 1, marginTop: -12 }}>‹</span>
    <HealthAgentAvatar size={124} />
    <div>
      <div style={{ color: color.text, fontSize: 58, fontWeight: 700 }}>Health agent</div>
      <div style={{ color: color.muted, fontSize: 40, marginTop: 4 }}>replies to workout events</div>
    </div>
  </div>
);

const Sender: React.FC<{ avatar: React.ReactNode; name: string; tint: string; tag?: string }> = ({ avatar, name, tint, tag }) => (
  <div style={{ display: "flex", alignItems: "center", gap: 24 }}>
    {avatar}
    <span style={{ fontFamily: font.ui, fontWeight: 600, fontSize: 48, color: tint }}>{name}</span>
    {tag && (
      <span
        style={{
          marginLeft: "auto",
          fontFamily: font.mono,
          fontSize: 36,
          color: color.accent,
          background: color.accentSoft,
          borderRadius: 40,
          padding: "10px 28px",
        }}
      >
        {tag}
      </span>
    )}
  </div>
);

const EventCard: React.FC = () => (
  <div
    style={{
      background: color.surface,
      border: `3px solid ${color.hairline}`,
      borderRadius: 52,
      padding: "44px 48px 40px",
    }}
  >
    <Sender avatar={<PulseBotAvatar size={88} />} name="Pulse Commit" tint={color.accent} tag="workout" />
    <div style={{ fontFamily: font.ui, fontWeight: 800, fontSize: 92, letterSpacing: -2, color: color.text, margin: "36px 0 22px" }}>
      {DEMO_WORKOUT.type}
    </div>
    {WORKOUT_FACTS.map(({ label, value }, i) => (
      <div
        key={label}
        style={{
          display: "flex",
          justifyContent: "space-between",
          alignItems: "baseline",
          padding: "22px 0",
          borderTop: i > 0 ? `3px solid ${color.divider}` : "none",
        }}
      >
        <span style={{ fontFamily: font.ui, fontSize: 52, color: color.muted }}>{label}</span>
        <span style={{ fontFamily: font.mono, fontWeight: 600, fontSize: 60, color: color.text }}>{value}</span>
      </div>
    ))}
  </div>
);

const Reply: React.FC = () => (
  <div
    style={{
      background: "#13253a",
      border: "3px solid rgba(106,178,242,0.28)",
      borderRadius: "52px 52px 52px 16px",
      padding: "44px 48px 50px",
    }}
  >
    <Sender avatar={<HealthAgentAvatar size={88} />} name="Health agent" tint="#6ab2f2" />
    <div style={{ fontFamily: font.ui, fontSize: 64, lineHeight: 1.3, color: color.text, marginTop: 32 }}>
      <ReplyText lines={WORKOUT_REPLY} gap={24} />
    </div>
  </div>
);

export const WorkoutChatScene: React.FC = () => (
  <div style={{ position: "absolute", inset: 0, width: SCREEN.width, height: SCREEN.height, background: color.bg }}>
    <StatusBar clock={APP_CLOCK} signal />
    <Header />
    <div style={{ position: "absolute", left: MARGIN, right: MARGIN, top: 420, display: "flex", flexDirection: "column", gap: 44 }}>
      <EventCard />
      <Reply />
    </div>
    <div
      style={{
        position: "absolute",
        left: MARGIN,
        right: MARGIN,
        top: 2420,
        height: 124,
        borderRadius: 62,
        background: color.surface,
        border: `3px solid ${color.hairline}`,
        display: "flex",
        alignItems: "center",
        padding: "0 52px",
        boxSizing: "border-box",
        fontFamily: font.ui,
        fontSize: 46,
        color: color.dim,
      }}
    >
      Message
    </div>
  </div>
);
