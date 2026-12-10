export default function HomePage() {
  return (
    <main className="mx-auto flex min-h-screen max-w-4xl flex-col justify-between px-6 py-16 sm:px-10">
      <header className="border-b border-stone-200 pb-6">
        <p className="text-sm font-medium tracking-widest text-stone-600">
          TIANAH EMPIRE
        </p>
      </header>

      <section className="my-auto py-16">
        <h1 className="max-w-2xl font-serif text-4xl font-semibold tracking-tight text-stone-900 sm:text-5xl">
          Curated thrift, bespoke dressmaking, and pattern drafting.
        </h1>
        <p className="mt-6 max-w-xl text-base leading-7 text-stone-600">
          The Next.js App Router and TypeScript application foundation is
          initialized. Catalog listings, customer portals, and administrative
          workflows will follow in subsequent build steps.
        </p>

        <dl className="mt-12 grid gap-8 border-t border-stone-200 pt-8 sm:grid-cols-3">
          <div>
            <dt className="text-sm font-semibold text-stone-900">
              Curated Thrift Clothing
            </dt>
            <dd className="mt-2 text-sm leading-6 text-stone-600">
              One-of-one curated garments priced in NGN with 24-hour reservation
              holds.
            </dd>
          </div>
          <div>
            <dt className="text-sm font-semibold text-stone-900">
              Custom Dressmaking
            </dt>
            <dd className="mt-2 text-sm leading-6 text-stone-600">
              Made-to-measure womenswear tailored from inch-based client
              measurements.
            </dd>
          </div>
          <div>
            <dt className="text-sm font-semibold text-stone-900">
              Pattern Drafting
            </dt>
            <dd className="mt-2 text-sm leading-6 text-stone-600">
              Bespoke digital and physical pattern deliverables drafted to
              specification.
            </dd>
          </div>
        </dl>
      </section>

      <footer className="border-t border-stone-200 pt-6 text-xs text-stone-500">
        <span>TIANAH EMPIRE</span>
      </footer>
    </main>
  );
}
