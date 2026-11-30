#if DEBUG

  import Foundation

  /// The hero project's files: a small TypeScript shop whose checkout test is flaky, before
  /// and after the session that fixed it. Short, so every file fits a pane without scrolling.
  nonisolated enum Lumen {
    static let packageJSON = """
      {
        "name": "lumen",
        "private": true,
        "type": "module",
        "scripts": {
          "dev": "vite",
          "test": "vitest"
        },
        "devDependencies": {
          "typescript": "^5.9.0",
          "vite": "^7.2.0",
          "vitest": "^4.0.0"
        }
      }

      """

    static let readme = """
      # Lumen

      The Lumen storefront: catalogue, cart and checkout.

      ```sh
      pnpm install
      pnpm dev
      ```

      """

    static let cart = """
      export interface LineItem {
        sku: string;
        name: string;
        unitPrice: number;
        quantity: number;
      }

      export interface Cart {
        items: LineItem[];
        currency: "EUR" | "USD";
      }

      export function subtotal(cart: Cart): number {
        return cart.items.reduce((sum, item) => sum + item.unitPrice * item.quantity, 0);
      }

      """

    static let discounts = """
      import type { Cart } from "../cart/cart";

      export interface Sale {
        name: string;
        percentOff: number;
        endsAt: Date;
      }

      export const spring: Sale = {
        name: "Spring",
        percentOff: 10,
        endsAt: new Date("2026-04-30T23:59:59"),
      };

      export function springDiscount(cart: Cart, sale: Sale, today = new Date(Date.now())): number {
        if (today > sale.endsAt) return 0;
        return cart.items.length > 0 ? sale.percentOff / 100 : 0;
      }

      """

    static let totalBefore = """
      import { type Cart, subtotal } from "../cart/cart";
      import { type Sale, springDiscount } from "./discounts";

      export function totalFor(cart: Cart, sale: Sale): number {
        const base = subtotal(cart);
        const discount = springDiscount(cart, sale);
        return Math.round(base * (1 - discount) * 100) / 100;
      }

      """

    static let totalAfter = """
      import { type Cart, subtotal } from "../cart/cart";
      import { type Clock, systemClock } from "./clock";
      import { type Sale, springDiscount } from "./discounts";

      export function totalFor(
        cart: Cart,
        sale: Sale,
        clock: Clock = systemClock,
      ): number {
        const base = subtotal(cart);
        const discount = springDiscount(cart, sale, clock.now());
        return Math.round(base * (1 - discount) * 100) / 100;
      }

      """

    static let totalEditOld = """
      import { type Sale, springDiscount } from "./discounts";

      export function totalFor(cart: Cart, sale: Sale): number {
        const base = subtotal(cart);
        const discount = springDiscount(cart, sale);
      """

    static let totalEditNew = """
      import { type Clock, systemClock } from "./clock";
      import { type Sale, springDiscount } from "./discounts";

      export function totalFor(
        cart: Cart,
        sale: Sale,
        clock: Clock = systemClock,
      ): number {
        const base = subtotal(cart);
        const discount = springDiscount(cart, sale, clock.now());
      """

    static let clock = """
      export interface Clock {
        now(): Date;
      }

      export const systemClock: Clock = { now: () => new Date() };

      export const fixedClock = (at: Date): Clock => ({ now: () => at });

      """

    static let totalTestBefore = """
      import { describe, expect, it } from "vitest";
      import { totalFor } from "./total";

      const cart = {
        currency: "EUR" as const,
        items: [{ sku: "LMP-01", name: "Desk lamp", unitPrice: 49.9, quantity: 2 }],
      };

      describe("totalFor", () => {
        it("applies the spring sale on its last day", () => {
          const endsAt = new Date();
          endsAt.setHours(23, 59, 59, 0);
          expect(totalFor(cart, { name: "Spring", percentOff: 10, endsAt })).toBe(89.82);
        });
      });

      """

    static let totalTestAfter = """
      import { describe, expect, it } from "vitest";
      import { fixedClock } from "./clock";
      import { totalFor } from "./total";

      const cart = {
        currency: "EUR" as const,
        items: [{ sku: "LMP-01", name: "Desk lamp", unitPrice: 49.9, quantity: 2 }],
      };

      describe("totalFor", () => {
        it("applies the spring sale on its last day", () => {
          const endsAt = new Date("2026-04-30T23:59:59");
          const noon = fixedClock(new Date("2026-04-30T12:00:00"));
          expect(totalFor(cart, { name: "Spring", percentOff: 10, endsAt }, noon)).toBe(89.82);
        });
      });

      """

    static let testEditOld = """
          const endsAt = new Date();
          endsAt.setHours(23, 59, 59, 0);
          expect(totalFor(cart, { name: "Spring", percentOff: 10, endsAt })).toBe(89.82);
      """

    static let testEditNew = """
          const endsAt = new Date("2026-04-30T23:59:59");
          const noon = fixedClock(new Date("2026-04-30T12:00:00"));
          expect(totalFor(cart, { name: "Spring", percentOff: 10, endsAt }, noon)).toBe(89.82);
      """

    static let testRun = """
       RUN  v4.0.8 /lumen

       ✓ src/checkout/total.test.ts (50 tests) 41ms
       ✓ src/checkout/discounts.test.ts (150 tests) 63ms

       Test Files  2 passed (2)
            Tests  200 passed (200)
         Duration  612ms
      """

    static let webhookExcerpt = """
      export async function handle(event: Stripe.Event): Promise<Response> {
        if (await wasSeen(event.id)) return ok();
        if (event.type !== "payment_intent.succeeded") return ok();

        const intent = event.data.object as Stripe.PaymentIntent;
        const order = await orders.byIntent(intent.id);
        if (!order) return notFound();

        await capturePayment(order, intent.amount_received);
        await orders.markPaid(order.id, intent.id);

        await markSeen(event.id);
        return ok();
      }

      """

    /// The handler the Codex review reads: `handle` starts on line 17, so `wasSeen` is on
    /// line 18 and `markSeen` on line 28, as the review says.
    static let webhook =
      """
      import type Stripe from "stripe";
      import { orders } from "../orders/store";
      import { capturePayment } from "./capture";
      import { markSeen, wasSeen } from "./events";

      const ok = () => new Response(null, { status: 200 });
      const notFound = () => new Response(null, { status: 404 });

      /**
       * Stripe's webhook. Stripe retries a delivery until it gets a 2xx,
       * and may deliver one event more than once.
       * Handling one twice must not move money twice.
       *
       * Only `payment_intent.succeeded` moves money here; the rest is
       * acknowledged and dropped.
       */

      """ + webhookExcerpt

    static let settings = """
      import { Section, Toggle } from "../ui";

      export function SettingsPage() {
        return (
          <Section title="Notifications">
            <Toggle label="Order updates" setting="notify.orders" />
            <Toggle label="Price drops" setting="notify.prices" />
          </Section>
        );
      }

      """

    /// The refund path the review stages' Codex finds still reading the time itself.
    static let refund = """
      import { type Cart, subtotal } from "../cart/cart";
      import { type Sale, springDiscount } from "./discounts";

      export interface Order {
        cart: Cart;
        sale: Sale;
        placedAt: Date;
      }

      export function refundFor(order: Order): number {
        const base = subtotal(order.cart);
        const discount = springDiscount(order.cart, order.sale);
        return Math.round(base * (1 - discount) * 100) / 100;
      }

      """

    static let refundEditOld = "  const discount = springDiscount(order.cart, order.sale);"
    static let refundEditNew =
      "  const discount = springDiscount(order.cart, order.sale, order.placedAt);"

    /// The dark palette Grok Build writes once the theme session moved to it.
    static let themeCSS = """
      :root[data-theme="dark"] {
        --surface: #16171c;
        --surface-raised: #1f2027;
        --text: #ecebe8;
        --text-dim: #9b9a96;
        --accent: #8ab4ff;
      }

      @media (prefers-color-scheme: dark) {
        :root[data-theme="system"] {
          --surface: #16171c;
          --text: #ecebe8;
        }
      }

      """

    /// `text` as Claude Code's Read returns it: each line numbered, a tab, the line.
    static func numbered(_ text: String) -> String {
      text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().enumerated()
        .map { String(format: "%6d\t", $0.offset + 1) + $0.element }
        .joined(separator: "\n")
    }
  }

#endif
