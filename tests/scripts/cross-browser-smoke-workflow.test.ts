import { readFileSync } from "node:fs";
import { resolve } from "node:path";

import { describe, expect, it } from "vitest";

const workflow = readFileSync(
  resolve(".github/workflows/cross-browser-smoke.yml"),
  "utf8",
).replaceAll("\r\n", "\n");

describe("scheduled cross-browser smoke workflow", () => {
  it("runs only the bounded smoke contract for every supported compatibility project", () => {
    expect(workflow).toContain("schedule:");
    expect(workflow).toContain(
      "project: [firefox, webkit, mobile-chrome, mobile-safari]",
    );
    expect(workflow).toContain(
      "playwright test e2e/cross-browser-smoke.spec.ts --project=\"$SMOKE_PROJECT\"",
    );
    expect(workflow).toContain("fail-fast: false");
    expect(workflow).not.toContain("--no-deps");
    expect(workflow).not.toContain("continue-on-error: true");
    expect(workflow).not.toContain("visual-regression");
    expect(workflow).not.toContain("pnpm test:e2e\n");
  });

  it("uses the locked Playwright image for all projects, including Chromium auth setup", () => {
    expect(workflow).not.toContain("playwright install");
    expect(workflow).not.toContain("matrix.browser");
    expect(workflow).toContain("require('@playwright/test/package.json').version");
    expect(workflow).toContain("mcr.microsoft.com/playwright:v${version}-noble");
    expect(workflow).toMatch(/docker pull .*&[\s\S]*?supabase start[\s\S]*?wait "\$pull_pid"/);
    expect(workflow).toContain("IMAGE: ${{ steps.prepare.outputs.image }}");
    expect(workflow).toContain("docker run --pull=never");
    expect(workflow).toContain("--network=host");
    expect(workflow).toContain("run-server");
    expect(workflow).toContain("--host 127.0.0.1 --port 9323");
    expect(workflow).toContain("endpoint=ws://127.0.0.1:9323/");
    expect(workflow).toContain(
      "PW_TEST_CONNECT_WS_ENDPOINT: ${{ steps.browsers.outputs.endpoint }}",
    );
    expect(workflow).toMatch(/Stop prebuilt Playwright browser server\n +if: always\(\)/);
    expect(workflow).toContain("docker rm --force smoke-playwright");
  });

  it("isolates state per project and retains per-project retry and flake evidence", () => {
    expect(workflow).toContain(
      "printf 'E2E_RUN_ID=gh-%s-%s-%s\\n' \"$GITHUB_RUN_ID\" \"$GITHUB_RUN_ATTEMPT\" \"$SMOKE_PROJECT\"",
    );
    expect(workflow).toContain("E2E_DATA_MODE=disposable");
    expect(workflow).toContain("if: always()");
    expect(workflow).toContain("playwright-smoke-${{ matrix.project }}-${{ github.run_id }}");
    expect(workflow).toContain("playwright-report/");
    expect(workflow).toContain("test-results/");
  });
});
