import { readFileSync } from "node:fs";

export interface ApiConfig {
  port: number;
  databaseUrl?: string;
  healthkitIngestToken?: string;
  corsOrigin: string;
  googleWebClientId?: string;
  appleWebClientId?: string;
  oidcIssuer?:string;
  oidcClientId?:string;
  publicBaseUrl?:string;
  webRoot?: string;
}

export function readConfig(env: NodeJS.ProcessEnv = process.env): ApiConfig {
  return {
    port: parseInt(env.PORT ?? "8080", 10),
    databaseUrl: env.DATABASE_URL,
    healthkitIngestToken: readSecret(env.HEALTHKIT_INGEST_TOKEN, env.HEALTHKIT_INGEST_TOKEN_FILE),
    corsOrigin: env.CORS_ORIGIN ?? (env.NODE_ENV === "production" ? "" : "http://localhost:5173"),
    googleWebClientId: env.GOOGLE_WEB_CLIENT_ID,
    appleWebClientId: env.APPLE_WEB_CLIENT_ID,
    oidcIssuer:env.OIDC_ISSUER,
    oidcClientId:env.OIDC_CLIENT_ID,
    publicBaseUrl:env.PUBLIC_BASE_URL,
    webRoot: env.WEB_ROOT
  };
}

function readSecret(value?: string, filePath?: string): string | undefined {
  if (value) {
    return value;
  }

  if (!filePath) {
    return undefined;
  }

  const secret = readFileSync(filePath, "utf8").trim();
  return secret || undefined;
}
