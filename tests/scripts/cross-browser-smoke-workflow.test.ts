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

  it("uses prebuilt browsers for both WebKit projects and keeps Chromium for auth", () => {
    for (const project of ["webkit", "mobile-safari"]) {
      expect(workflow).toContain(`- project: ${project}\n            browser: webkit`);
    }
    const native = workflow.slice(
      workflow.indexOf("- name: Install setup"),
      workflow.indexOf("- name: Start prebuilt"),
    );
    expect(native).toContain("if: matrix.browser != 'webkit'");
    expect(native).toContain("engines=(chromium)");
    expect(native).toContain('engines+=("$BROWSER")');
    expect(native).toContain('playwright install --with-deps --only-shell "${engines[@]}"');

    const server = workflow.slice(
      workflow.indexOf("- name: Start prebuilt"),
      workflow.indexOf("- name: Build application"),
    );
    expect(server).toContain("if: matrix.browser == 'webkit'");
    expect(server).toContain("require('@playwright/test/package.json').version");
    expect(server).toContain("mcr.microsoft.com/playwright:v${version}-noble");
    expect(server).toContain("--network=host");
    expect(server).toContain("run-server");
    expect(server).toContain("--host 127.0.0.1 --port 9323");
    expect(server).toContain("endpoint=ws://127.0.0.1:9323/");
    expect(workflow).toContain("PW_TEST_CONNECT_WS_ENDPOINT: ${{ steps.webkit_server.outputs.endpoint }}");
    expect(workflow).toContain("if: always() && matrix.browser == 'webkit'");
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
