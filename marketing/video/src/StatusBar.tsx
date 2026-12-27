import { SCREEN } from "./layout";
import { color, font } from "./theme";

const Signal: React.FC = () => (
  <svg width={64} height={42} viewBox="0 0 64 42">
    {[12, 21, 31, 42].map((h, i) => (
      <rect key={h} x={i * 17} y={42 - h} width={12} height={h} rx={3.5} fill={color.text} />
    ))}
  </svg>
);

const Wifi: React.FC = () => (
  <svg width={60} height={44} viewBox="0 0 60 44">
    <path d="M30,44 L20,33 A15,15 0 0 1 40,33 Z" fill={color.text} />
    <path d="M13,26 A24,24 0 0 1 47,26" fill="none" stroke={color.text} strokeWidth={7.5} />
    <path d="M4,15 A37,37 0 0 1 56,15" fill="none" stroke={color.text} strokeWidth={7.5} />
  </svg>
);

export const StatusBar: React.FC<{ clock?: string; signal?: boolean }> = ({ clock = "09:41", signal = false }) => (
  <div
    style={{
      position: "absolute",
      left: 0,
      top: 0,
      width: SCREEN.width,
      height: 160,
      display: "flex",
      alignItems: "center",
      justifyContent: "space-between",
      padding: signal ? "24px 84px 0 150px" : "24px 110px 0 150px",
      boxSizing: "border-box",
      fontFamily: font.ui,
      fontWeight: 600,
      fontSize: 52,
      color: color.text,
    }}
  >
    <span>{clock}</span>
    <div style={{ display: "flex", alignItems: "center", gap: signal ? 18 : 10 }}>
      {signal && <Signal />}
      {signal && <Wifi />}
      <div style={{ width: 78, height: 38, borderRadius: 11, border: `4px solid ${color.muted}`, padding: 4, boxSizing: "border-box" }}>
        <div style={{ width: "100%", height: "100%", borderRadius: 5, background: color.success }} />
      </div>
    </div>
  </div>
);
