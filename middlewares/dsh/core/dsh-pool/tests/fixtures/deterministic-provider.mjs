import { createServer } from "node:http";

const port = Number(process.env.PORT ?? "13250");
const responseDelayMs = Number(process.env.DETERMINISTIC_RESPONSE_DELAY_MS ?? "0");

const server = createServer((request, response) => {
  let body = "";
  request.setEncoding("utf8");
  request.on("data", chunk => { body += chunk; });
  request.on("end", () => {
    let marker = "OPENMUSE-DETERMINISTIC-RESPONSE";
    try {
      const payload = JSON.parse(body);
      const messages = Array.isArray(payload.messages) ? payload.messages : [];
      const text = messages
        .filter(message => message?.role === "user")
        .map(message => String(message?.content ?? ""))
        .join("\n");
      marker = [...text.matchAll(/(?:CLOUD|DESKTOP)-[A-Z0-9-]+/gu)].at(-1)?.[0] ?? marker;
    } catch {
      // Malformed provider requests still receive a deterministic response;
      // DSH owns request validation before this fixture boundary.
    }
    const complete = () => {
      response.writeHead(200, { "content-type": "text/event-stream" });
      response.end([
        'data: {"choices":[{"delta":{"role":"assistant","content":null,"reasoning_content":""}}]}',
        `data: ${JSON.stringify({ choices: [{ delta: { content: marker } }] })}`,
        'data: {"choices":[{"delta":{"content":""},"finish_reason":"stop"}],"usage":{"prompt_tokens":3,"completion_tokens":1}}',
        "data: [DONE]",
        "",
      ].join("\n\n"));
    };
    if (responseDelayMs > 0 && marker.startsWith("DESKTOP-RUNNING-")) {
      setTimeout(complete, responseDelayMs);
    } else {
      complete();
    }
  });
});

server.listen(port, "127.0.0.1", () => {
  process.stdout.write(`deterministic-provider http://127.0.0.1:${port}\n`);
});
