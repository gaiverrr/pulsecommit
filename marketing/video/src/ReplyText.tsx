import type { ReplyPart } from "./demo";
import { color, font } from "./theme";

export const ReplyText: React.FC<{ lines: ReplyPart[][]; gap?: number }> = ({ lines, gap = 0 }) => (
  <>
    {lines.map((line, i) => (
      <div key={i} style={{ marginTop: i > 0 ? gap : 0 }}>
        {line.map((part, j) => (
          <span
            key={j}
            style={part.mono ? { fontFamily: font.mono, fontSize: "0.92em", color: color.accent, whiteSpace: "nowrap" } : {}}
          >
            {part.text}
          </span>
        ))}
      </div>
    ))}
  </>
);
