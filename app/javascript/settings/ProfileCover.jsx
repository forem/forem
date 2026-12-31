import { h } from 'preact';

function City({ seed }) {
  return (
    <g shapeRendering="crispEdges">
      {[0, 1].map((layer) => (
        <g key={layer} fill={layer ? 'var(--ridge)' : 'var(--far)'}>
          {Array.from({ length: 30 }, (_, i) => {
            const height =
              8 + ((seed + 37 * i + 17 * layer) % 35) + Math.abs(i - 18) * 1.3;
            return (
              <g
                key={i}
                transform={`translate(${i * 20 - layer * 8} ${111 - height + layer * 13})`}
              >
                <rect width="21" height="90" />
                {i % 3 === 1 && <path d="M4 0v-5h10v5M8 -5v-10h1v10" />}
                {layer === 1 &&
                  Array.from(
                    { length: 12 },
                    (_, j) =>
                      (seed + i * 7 + j * j) % 8 < 4 && (
                        <rect
                          key={j}
                          fill="var(--glow)"
                          opacity=".78"
                          x={3 + (j % 3) * 5}
                          y={4 + Math.floor(j / 3) * 7}
                          width="2"
                          height="3"
                        />
                      ),
                  )}
              </g>
            );
          })}
        </g>
      ))}
      <path d="M0 111h600v24H0z" fill="var(--ink-art)" />
      {[0, 1, 2, 3, 4].map((i) => (
        <g key={i} transform={`translate(${202 + i * 47} 94)`}>
          <path d="M0 16V3h3V0h39v3h3v13z" fill="var(--ink-art)" />
          <path
            d="M4 4h7v6H4zm10 0h7v6h-7zm10 0h7v6h-7zm10 0h7v6h-7z"
            fill="var(--sun)"
          />
          <path d="M1 13h43" stroke="var(--glow)" strokeWidth="2" />
        </g>
      ))}
      {Array.from({ length: 10 }, (_, i) => (
        <path
          key={i}
          d={`M${i * 70 - 20} 113V67h2v46m-2-45q35 11 70 0`}
          stroke="var(--ink-art)"
          strokeWidth="1.1"
          fill="none"
        />
      ))}
    </g>
  );
}

function Coast() {
  return (
    <g>
      <path d="M0 73L74 56 150 79 180 68 250 84H600V135H0Z" fill="var(--far)" />
      <path fill="var(--ridge)" d="M0 88H600V135H0Z" />
      {Array.from({ length: 45 }, (_, i) => (
        <path
          key={i}
          d={`M${(i * 71) % 570} ${90 + ((i * 9) % 44)}h${12 + ((i * 23) % 47)}`}
          stroke="var(--sky)"
          opacity=".7"
        />
      ))}
      {Array.from({ length: 12 }, (_, i) => (
        <path
          key={i}
          d={`M${356 + ((i * 19) % 37)} ${89 + i * 4}h${22 + ((i * 13) % 46)}`}
          stroke="var(--sun)"
          strokeWidth="2"
        />
      ))}
      <path
        d="M0 82l74-11 57 23 47 6 85 35H0ZM351 135l57-21 26-25 32-5 16-12 60-12 58-38v113Z"
        fill="var(--ink-art)"
      />
      <g transform="translate(448 22)">
        <path
          d="M-2 66l6-50h15l6 47Z"
          stroke="var(--ink-art)"
          strokeWidth="2"
          fill="var(--sun)"
        />
        <path d="M3 29h17l2 11H1Z" fill="var(--glow)" />
        <path d="M0 18h24v-4H0zM1 5l11-9L23 5Z" fill="var(--ink-art)" />
        <rect
          x="5"
          y="5"
          width="14"
          height="9"
          fill="var(--glow)"
          stroke="var(--ink-art)"
          strokeWidth="2"
        />
        <path d="M10 66V53h5v13zm6-48h3l6 45h-8z" fill="var(--ink-art)" />
      </g>
    </g>
  );
}

function Hills({ seed }) {
  return (
    <g>
      <path
        d="M0 84 88 37 148 63 202 30 290 83 319 66 359 76 448 28 539 72 600 32V135H0Z"
        fill="var(--far)"
      />
      <path d="M0 49q115 0 218 53Q450 72 600 45V135H0Z" fill="var(--ridge)" />
      <path
        d="M0 105Q144 39 360 101Q490 68 600 80V135H0Z"
        fill="var(--ink-art)"
      />
      <path
        d="M325 135q-25-15 31-31t-68-17q134-3 95 16t-12 32"
        fill="var(--sun)"
      />
      {Array.from({ length: 58 }, (_, i) => {
        const x = (i * 83 + seed) % 598;
        return (
          (x < 290 || x > 405) && (
            <circle
              key={i}
              cx={x}
              cy={102 + ((i * 7) % 35)}
              r={1 + (i % 3)}
              fill={i % 3 ? 'var(--glow)' : 'var(--sun)'}
            />
          )
        );
      })}
    </g>
  );
}

export function ProfileCover({ name, username }) {
  const seed = Array.from(username).reduce(
    (sum, ch) => (sum * 31 + ch.codePointAt(0)) % 997,
    0,
  );
  const Scene = { city: City, coast: Coast, hills: Hills }[name] || City;
  return (
    <div aria-hidden="true" className={`studio-cover art-${name}`}>
      <svg viewBox="0 0 600 135" preserveAspectRatio="xMidYMid slice">
        <circle cx="379" cy="57" r="47" fill="var(--sun)" opacity=".23" />
        <circle cx="379" cy="57" r="37" fill="var(--sun)" />
        {Array.from({ length: 14 }, (_, i) => (
          <path
            key={i}
            d={`M${(seed + i * 131) % 593} ${5 + ((i * 17) % 51)}h${13 + ((i * 7) % 49)}`}
            stroke="var(--sun)"
            strokeWidth={(i % 3) + 1}
            opacity=".38"
          />
        ))}
        {[0, 1, 2].map((i) => (
          <path
            key={i}
            transform={`translate(${246 + i * 24} ${18 + ((i * 11) % 18)})`}
            d="M0 0q6 0 9 5 3-6 9-7"
            fill="none"
            stroke="var(--ink-art)"
            strokeWidth="1.8"
            strokeLinecap="round"
          />
        ))}
        <Scene seed={seed} />
      </svg>
    </div>
  );
}
