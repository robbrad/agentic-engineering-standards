---
inclusion: fileMatch
fileMatchPattern:
  - "**/*.ts"
  - "**/*.tsx"
  - "**/tsconfig*.json"
---

# TypeScript Style

These are team decisions beyond what the compiler and linter enforce. In existing code, follow its conventions.

## Compiler and linter
New projects turn on these compiler options:

```json
{
  "compilerOptions": {
    "strict": true,
    "noUncheckedIndexedAccess": true,
    "noImplicitOverride": true,
    "noFallthroughCasesInSwitch": true
  }
}
```

Lint with typescript-eslint's `strictTypeChecked` and `stylisticTypeChecked` configs. They catch floating promises, `any`, and unnecessary conditions.

## Types
- Use `unknown`, not `any`, for values whose type isn't known yet, and narrow them. Parse untrusted data (request bodies, events, environment variables, third-party responses) with zod at the boundary, and derive the type with `z.infer`.
- Avoid type assertions (`as`) and non-null assertions (`!`). Where one is genuinely needed, add a comment saying why it's safe.
- Model states and results as discriminated unions, and handle every case. A `switch` over the discriminant ends with an exhaustive `never` check.
- Mark properties that are never reassigned as `readonly`, and accept arrays you don't mutate as `readonly` arrays.

## Modules
- Use named exports, not default exports.
- Use `import type` for type-only imports.

## Errors and async
- Throw `Error` subclasses created with `new`, never strings or plain objects. When wrapping an error, pass the original as `cause`.
- Treat caught errors as `unknown`, and narrow them with `instanceof` before use.
- Await or return every promise. Use `for...of` with `await`, or `Promise.all`, instead of `forEach` with an async callback.

## AWS SDK v3
- Import only the clients you use (for example `@aws-sdk/client-dynamodb`), and use `DynamoDBDocumentClient` from `@aws-sdk/lib-dynamodb` for DynamoDB items.
- Create clients at module scope, outside the handler.
