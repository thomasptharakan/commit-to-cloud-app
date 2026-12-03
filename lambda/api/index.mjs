import { randomUUID } from 'node:crypto';
import { DynamoDBClient } from '@aws-sdk/client-dynamodb';
import { DynamoDBDocumentClient, PutCommand, ScanCommand } from '@aws-sdk/lib-dynamodb';
import { GetSecretValueCommand, SecretsManagerClient } from '@aws-sdk/client-secrets-manager';

const ddb = DynamoDBDocumentClient.from(new DynamoDBClient({}));
const secrets = new SecretsManagerClient({});
const { TABLE_NAME, SMOKE_TOKEN_SECRET_ARN, STAGE, APP_VERSION } = process.env;
// The same code also runs in a container (container-app/), which sets RUNTIME.
const RUNTIME = process.env.RUNTIME ?? 'AWS Lambda';

let cachedToken; // fetched once per execution environment

const json = (statusCode, body) => ({
  statusCode,
  headers: { 'content-type': 'application/json' },
  body: JSON.stringify(body),
});

async function smokeToken() {
  if (!cachedToken) {
    const res = await secrets.send(new GetSecretValueCommand({ SecretId: SMOKE_TOKEN_SECRET_ARN }));
    cachedToken = res.SecretString;
  }
  return cachedToken;
}

export const handler = async (event) => {
  switch (event.routeKey) {
    case 'GET /':
      return json(200, { message: 'Hello from a pull request', stage: STAGE, version: APP_VERSION, runtime: RUNTIME });

    case 'GET /items': {
      const res = await ddb.send(new ScanCommand({ TableName: TABLE_NAME, Limit: 50 }));
      return json(200, { items: res.Items ?? [] });
    }

    case 'POST /items': {
      let body;
      try {
        // API Gateway base64-encodes bodies it doesn't treat as text, for example a form post from curl without a content type.
        const raw = event.isBase64Encoded ? Buffer.from(event.body ?? '', 'base64').toString('utf8') : event.body;
        body = JSON.parse(raw ?? '{}');
      } catch {
        return json(400, { error: 'Body must be JSON' });
      }
      if (typeof body.name !== 'string' || body.name.length === 0 || body.name.length > 100) {
        return json(400, { error: '"name" must be a string of 1-100 characters' });
      }
      const item = { id: randomUUID(), name: body.name, createdAt: new Date().toISOString() };
      await ddb.send(new PutCommand({ TableName: TABLE_NAME, Item: item }));
      return json(201, item);
    }

    case 'GET /admin/health': {
      const supplied = event.headers?.['x-smoke-token'];
      if (!supplied || supplied !== (await smokeToken())) {
        return json(401, { error: 'unauthorized' });
      }
      return json(200, { status: 'ok', stage: STAGE, version: APP_VERSION });
    }

    default:
      return json(404, { error: 'not found' });
  }
};
