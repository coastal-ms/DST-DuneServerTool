import { Icon } from './Icon'

export function DuneBaseBuilderCard() {
  return (
    <section aria-label="Dune Base Builder" className="card flex flex-wrap items-center justify-between gap-3 p-4">
      <div className="min-w-0 flex-1">
        <div className="flex flex-wrap items-center gap-2">
          <h3 className="font-semibold">Dune Base Builder</h3>
          <span className="rounded border border-warning/40 px-1.5 py-0.5 text-xs text-warning">Experimental</span>
        </div>
        <p className="mt-1 text-sm text-text-muted">
          Select <strong>Export</strong> beside your blueprint. Open Elo Vert’s Dune Base Builder, choose
          <strong> Save / load → Load file</strong>, and select the exported JSON to preview your base in 3D.
        </p>
        <p className="mt-2 text-sm text-warning">
          The builder may skip pieces it doesn’t support when loading a DST blueprint. Review the layout before exporting it back to DST.
        </p>
        <p className="mt-1 text-sm text-text-muted">
          To bring an edited layout back, choose <strong>Save for game export</strong> in the builder and import the resulting JSON in DST.
        </p>
      </div>
      <a className="btn-secondary shrink-0" href="https://tinkertownhq.com/dune-base-builder" target="_blank" rel="noopener noreferrer">
        <Icon name="ExternalLink" size={15} /> Open Base Builder
      </a>
    </section>
  )
}
