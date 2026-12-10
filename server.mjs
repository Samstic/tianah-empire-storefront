import http from "node:http";

const PORT = Number(process.env.PORT || 3000);
const HOST = "0.0.0.0";

const html = `<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>TIANAH EMPIRE — Foundation Preparation</title>
    <style>
      body {
        margin: 0;
        font-family: system-ui, -apple-system, sans-serif;
        background: #faf8f5;
        color: #1c1917;
        display: grid;
        place-items: center;
        min-height: 100vh;
        padding: 24px;
      }
      main {
        max-width: 560px;
        background: #ffffff;
        border: 1px solid #e7e5e4;
        padding: 32px;
      }
      h1 {
        margin: 0 0 12px;
        font-size: 1.5rem;
        letter-spacing: 0.04em;
      }
      p {
        margin: 0 0 12px;
        line-height: 1.6;
        color: #44403c;
      }
      p:last-child {
        margin-bottom: 0;
      }
    </style>
  </head>
  <body>
    <main>
      <h1>TIANAH EMPIRE</h1>
      <p>Workspace runtime initialized for foundation preparation.</p>
      <p>No storefront features, dependencies, or fabricated data have been added. Application scaffolding is awaiting architectural sign-off.</p>
    </main>
  </body>
</html>
`;

const server = http.createServer((req, res) => {
  if (req.url === "/health") {
    res.writeHead(200, { "Content-Type": "application/json; charset=utf-8" });
    res.end(JSON.stringify({ ok: true }));
    return;
  }

  res.writeHead(200, { "Content-Type": "text/html; charset=utf-8" });
  res.end(html);
});

server.listen(PORT, HOST, () => {
  console.log(`TIANAH EMPIRE preparation placeholder listening on http://${HOST}:${PORT}`);
});
