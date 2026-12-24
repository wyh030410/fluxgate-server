/** The dusk landscape of the provider cards. */
export function Landscape() {
  return (
    <svg viewBox="0 0 220 310" preserveAspectRatio="xMidYMid slice" aria-hidden="true">
      <defs>
        <linearGradient id="sky" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stopColor="#ece6db" />
          <stop offset=".5" stopColor="#eccfb8" />
          <stop offset="1" stopColor="#d98f6c" />
        </linearGradient>
        <linearGradient id="near" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stopColor="#5b3328" />
          <stop offset="1" stopColor="#2a1713" />
        </linearGradient>
      </defs>
      <rect width="220" height="310" fill="url(#sky)" />
      <circle className="sun" cx="66" cy="112" r="17" fill="#fff6e6" />
      <path fill="#cfa088" d="M0 176 34 148 62 170 98 134 138 172 170 146 220 180V310H0Z" />
      <path fill="#a66f58" d="M0 206 40 178 84 208 122 174 164 206 198 184 220 200V310H0Z" />
      <path fill="#7d4a3a" d="M0 232 52 206 96 236 144 202 186 232 220 218V310H0Z" />
      <path fill="url(#near)" d="M0 258 46 240 104 262 160 234 220 256V310H0Z" />
    </svg>
  )
}
