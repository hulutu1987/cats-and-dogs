// Opt-in transport for ordinary post notifications. One JSON object per stdin/stdout line.
import { createInterface } from "node:readline";
import { readFile } from "node:fs/promises";
import { createPrivateKey, sign } from "node:crypto";
import { connect } from "node:http2";

const label = { title: "cats&dogs", body: "你有一条新的互动通知。" };
const encode = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");
const now = () => Math.floor(Date.now() / 1000);
const cache = new Map();

async function cached(name, acquire) {
  const prior = cache.get(name);
  if (prior && prior.until > now() + 60) return prior;
  const value = await acquire();
  cache.set(name, value);
  return value;
}
function jwt(header, payload, key, algorithm, options = {}) {
  const body = [encode(header), encode(payload)].join(".");
  const signature = sign(algorithm, Buffer.from(body), {key: createPrivateKey(key), ...options});
  return body + "." + signature.toString("base64url");
}
async function apns(job) {
  const {CATS_DOGS_APNS_ENV: environment, CATS_DOGS_APNS_TOPIC: topic, CATS_DOGS_APNS_TEAM: team,
    CATS_DOGS_APNS_KEY_ID: keyId, CATS_DOGS_APNS_KEY_FILE: file} = process.env;
  if (!["sandbox", "production"].includes(environment) || !topic || !team || !keyId || !file) return "retry";
  const auth = await cached("apns", async () => ({
    token: jwt({alg:"ES256",kid:keyId}, {iss:team,iat:now()}, await readFile(file),
               "sha256", {dsaEncoding:"ieee-p1363"}), until: now()+3000
  }));
  const origin = environment === "sandbox" ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com";
  return new Promise((resolve) => {
    const client = connect(origin);
    let done = false;
    function finish(status) {
      if (done) return;
      done = true;
      clearTimeout(timer);
      client.destroy();
      resolve(status);
    }
    const timer = setTimeout(() => finish("retry"), 9000);
    client.on("error", () => finish("retry"));
    const request = client.request({
      ":method":"POST", ":path":"/3/device/"+encodeURIComponent(job.token), "authorization":"bearer "+auth.token,
      "apns-push-type":"alert", "apns-topic":topic, "apns-priority":"10", "apns-expiration":"0"
    });
    let status, response = "";
    request.setEncoding("utf8");
    request.on("response", headers => { status = headers[":status"]; });
    request.on("data", chunk => { if (response.length < 4096) response += chunk; });
    request.on("error", () => finish("retry"));
    request.on("close", () => finish("retry"));
    request.on("end", () => {
      let reason;
      try { reason=JSON.parse(response).reason; } catch {}
      if (status === 403 && reason === "ExpiredProviderToken") cache.delete("apns");
      // Topic/environment mismatches may be deployment errors. Keep registrations for diagnosis.
      finish(status === 200 ? "sent" : status === 410 && reason === "Unregistered" ? "invalid" : "retry");
    });
    request.end(JSON.stringify({aps:{alert:label,sound:"default"},notificationId:job.notificationId}));
  });
}
async function fcm(job) {
  const file=process.env.CATS_DOGS_FCM_ACCOUNT_FILE;
  if (!file) return "retry";
  const auth=await cached("fcm", async () => {
    const account=JSON.parse(await readFile(file,"utf8"));
    const endpoint="https://oauth2.googleapis.com/token";
    const assertion=jwt({alg:"RS256",typ:"JWT"}, {iss:account.client_email,
      aud:endpoint,scope:"https://www.googleapis.com/auth/firebase.messaging",iat:now(),exp:now()+3500},
      account.private_key, "RSA-SHA256");
    const result=await fetch(endpoint,{method:"POST",redirect:"error",signal:AbortSignal.timeout(6000),
      body:new URLSearchParams({grant_type:"urn:ietf:params:oauth:grant-type:jwt-bearer",assertion})});
    if (!result.ok) throw Error("token");
    const body=await result.json();
    if (!body.access_token || !account.project_id) throw Error("config");
    return {token:body.access_token,project:account.project_id,until:now()+Math.min(body.expires_in||300,3600)};
  });
  const url="https://fcm.googleapis.com/v1/projects/"+encodeURIComponent(auth.project)+"/messages:send";
  // Data-only delivery lets Android check the current account before showing an alert.
  const result=await fetch(url,{method:"POST",redirect:"error",signal:AbortSignal.timeout(6500),
    headers:{Authorization:"Bearer "+auth.token,"Content-Type":"application/json"},
    body:JSON.stringify({message:{token:job.token,data:{notificationId:job.notificationId},android:{priority:"HIGH",ttl:"0s"}}})});
  if (result.ok) return "sent";
  if (result.status === 401) cache.delete("fcm");
  const error = (await result.json()).error;
  const invalid = error?.details?.some(detail => detail.errorCode === "UNREGISTERED");
  return invalid ? "invalid" : "retry";
}
for await (const line of createInterface({input:process.stdin, crlfDelay:Infinity})) {
  let status = "retry";
  try {
    const job=JSON.parse(line);
    if (typeof job.token === "string" && job.token.length > 0 && typeof job.notificationId === "string" &&
        /^[A-Za-z0-9_-]{1,128}$/.test(job.notificationId)) {
      if (job.platform === "apns") status=await apns(job);
      if (job.platform === "fcm") status=await fcm(job);
    }
  } catch { /* Do not expose device identifiers, provider credentials or remote response bodies. */ }
  process.stdout.write(JSON.stringify({status})+"\n");
}
