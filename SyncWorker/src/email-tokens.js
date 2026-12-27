// 服务端渲染（登录邮件、确认登录页）的色彩令牌唯一真源。
// 邮件客户端和自包含确认页读不到 Windows/src/tokens.css，所以这里单独一份，值与 tokens.css 的强调色保持一致。
export const EMAIL_ACCENT = "#1F5EFF";
export const EMAIL_ON_ACCENT = "#FFFFFF";
export const PAGE_TOKENS_CSS = `:root{color-scheme:light dark;--bg:#FAF9F6;--card:#FFFFFF;--ink:#17191C;--muted:#5E646B;--line:#E4E3DD;--accent:#1F5EFF;--ok:#067647;--err:#B42318}
@media (prefers-color-scheme:dark){:root{--bg:#141619;--card:#1C1F24;--ink:#F1F3F5;--muted:#9CA3AF;--line:#2D323A;--accent:#4C82FF;--ok:#32D583;--err:#F97066}}`;
