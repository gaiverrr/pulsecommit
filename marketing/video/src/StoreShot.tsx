import { AbsoluteFill, Img, staticFile } from "remotion";
import { EVENING_REPLY, TELEGRAM_CLOCK } from "./demo";
import { SCREEN } from "./layout";
import { Phone } from "./Phone";
import { STORE_CAPTURE, STORE_SHOTS, STORE_SIZE, TELEGRAM_FRAME, isCaptured, type DrawnScreen, type FocusZoom } from "./store";
import { TelegramScene } from "./TelegramScene";
import { color, font } from "./theme";
import { WorkoutChatScene } from "./WorkoutChatScene";

export type StoreShotProps = { index: number; date: string; focus?: number[] };

const PHONE_TOP = 700;
const PHONE_HEIGHT = 2060;
const FOCUS_BOTTOM = 72;
const FOCUS_SIDE = 60;

const BEZEL = Math.round(PHONE_HEIGHT * 0.02);
const PHONE_SCALE = (PHONE_HEIGHT - BEZEL * 2) / STORE_CAPTURE.height;

const Focus: React.FC<{ screen: string; frame: number[]; zoom: FocusZoom }> = ({ screen, frame, zoom }) => {
  const [x, y, w, h] = frame;
  const cropW = w * (zoom.widthShare ?? 1);
  const scale = zoom.width / cropW;
  const height = h * scale;
  const onScreen = (pixels: number) => PHONE_TOP + BEZEL + pixels * PHONE_SCALE;
  const top = zoom.anchor === "top" ? onScreen(y) : onScreen(y + h / 2) - height / 2;
  const slack = STORE_SIZE.width - zoom.width;
  return (
    <div
      style={{
        position: "absolute",
        left: zoom.align === "right" ? slack - FOCUS_SIDE : slack / 2,
        top: Math.min(top + (zoom.offset ?? 0), STORE_SIZE.height - FOCUS_BOTTOM - height),
        width: zoom.width,
        height,
        borderRadius: zoom.radius ?? 48,
        overflow: "hidden",
        background: "#000",
        boxShadow: `0 0 0 4px ${color.accent}, 0 0 0 22px ${color.bg}`,
      }}
    >
      <Img
        src={staticFile(`store/${screen}.png`)}
        style={{
          position: "absolute",
          left: -x * scale,
          top: -y * scale,
          width: STORE_CAPTURE.width * scale,
          height: STORE_CAPTURE.height * scale,
          maxWidth: "none",
        }}
      />
    </div>
  );
};

const Drawn: React.FC<{ screen: DrawnScreen; date: string }> = ({ screen, date }) =>
  screen === "telegram" ? (
    <TelegramScene frame={TELEGRAM_FRAME} date={date} clock={TELEGRAM_CLOCK} signal reply={EVENING_REPLY} large />
  ) : (
    <WorkoutChatScene />
  );

export const StoreShot: React.FC<StoreShotProps> = ({ index, date, focus }) => {
  const shot = STORE_SHOTS[index];
  const screen = isCaptured(shot.screen) ? STORE_CAPTURE : SCREEN;
  return (
    <AbsoluteFill style={{ background: color.bg, alignItems: "center" }}>
      <div
        style={{
          position: "absolute",
          top: 120,
          left: 90,
          right: 90,
          height: PHONE_TOP - 180,
          display: "flex",
          flexDirection: "column",
          justifyContent: "center",
          alignItems: "center",
          textAlign: "center",
        }}
      >
        <div style={{ fontFamily: font.mono, fontSize: 44, color: color.accent, marginBottom: 34 }}>{shot.kicker}</div>
        <div
          style={{
            fontFamily: font.ui,
            fontWeight: 800,
            fontSize: 104,
            lineHeight: 1.08,
            letterSpacing: -2,
            color: color.text,
            textWrap: "balance",
            whiteSpace: "pre-line",
          }}
        >
          {shot.title}
        </div>
      </div>
      <div style={{ position: "absolute", top: PHONE_TOP }}>
        <Phone height={PHONE_HEIGHT} screen={screen}>
          {isCaptured(shot.screen) ? (
            <Img
              src={staticFile(`store/${shot.screen}.png`)}
              style={{ position: "absolute", left: 0, top: 0, width: screen.width, height: screen.height }}
            />
          ) : (
            <Drawn screen={shot.screen} date={date} />
          )}
        </Phone>
      </div>
      {focus && shot.focus && <Focus screen={shot.screen} frame={focus} zoom={shot.focus} />}
    </AbsoluteFill>
  );
};
