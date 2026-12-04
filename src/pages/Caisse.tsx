import { useEffect, useRef, useState } from 'react'
import { supabase } from '../lib/supabase'
import { dollars } from '../lib/format'
import type { Message, Partenaire } from '../lib/types'

type Tarif = { cle: string; libelle: string; prix: number }

type Ligne =
  | { id: number; type: 'reparation'; cle: string; libelle: string; prix: number; quantite: number }
  | { id: number; type: 'custom'; prixUsine: number }

/** Ligne de l'employé dans le calcul de la semaine (fonction SQL mon_salaire). */
type Salaire = {
  benefice: number
  /** Salaire minimum du barème, toujours versé. */
  salaire: number
  prime_pct: number
  /** Prime provisoire : elle bouge jusqu'à la clôture de la semaine. */
  prime: number
}

export default function Caisse() {
  const [tarifs, setTarifs] = useState<Tarif[]>([])
  const [partenaires, setPartenaires] = useState<Partenaire[]>([])
  const [commissionPct, setCommissionPct] = useState(100)
  const [erreur, setErreur] = useState<string | null>(null)

  const [lignes, setLignes] = useState<Ligne[]>([])
  const [partenaireId, setPartenaireId] = useState('')
  // Matricule du client chez le partenaire, demandé par certains partenaires (ex. NSPD).
  const [matricule, setMatricule] = useState('')
  const [saisieUsine, setSaisieUsine] = useState('')
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState<Message | null>(null)
  // Incrémenté après chaque ticket validé pour recharger le salaire.
  const [version, setVersion] = useState(0)
  const prochainId = useRef(1)

  useEffect(() => {
    if (!supabase) return
    Promise.all([
      supabase.from('tarifs').select('cle, libelle, prix').order('ordre'),
      supabase.from('reglages').select('cle, valeur'),
      supabase
        .from('partenaires')
        .select('id, nom, actif, remise_pct, matricule_requis')
        .eq('actif', true)
        .order('nom'),
    ]).then(([t, r, p]) => {
      const err = t.error ?? r.error ?? p.error
      if (err) setErreur(err.message)
      setTarifs((t.data as Tarif[] | null) ?? [])
      setPartenaires((p.data as Partenaire[] | null) ?? [])
      for (const reglage of r.data ?? []) {
        if (reglage.cle === 'commission_custom_pct') setCommissionPct(Number(reglage.valeur))
      }
    })
  }, [])

  if (erreur) return <p className="notice erreur">Chargement impossible : {erreur}</p>

  const partenaire = partenaires.find((p) => String(p.id) === partenaireId) ?? null
  const matriculeManquant = Boolean(partenaire?.matricule_requis) && matricule.trim() === ''
  // Remise propre au partenaire choisi (réglée dans l'onglet Partenaires).
  const remise = partenaire ? Math.min(Number(partenaire.remise_pct), 100) : 0

  // Mêmes calculs que la fonction SQL enregistrer_ticket, qui fait foi.
  const beneficeBrut = (l: Ligne) =>
    l.type === 'reparation' ? l.prix * l.quantite : (l.prixUsine * commissionPct) / 100
  const benefice = (l: Ligne) => Math.round((beneficeBrut(l) * (100 - remise)) / 100)

  const totalBenefice = lignes.reduce((s, l) => s + benefice(l), 0)
  const totalUsine = lignes.reduce((s, l) => s + (l.type === 'custom' ? l.prixUsine : 0), 0)

  // Avec un partenaire, seuls les articles à prix fixe vont sur sa facture :
  // les customs sont payés directement par le client, remise comprise.
  const surFacture = partenaire
    ? lignes.reduce((s, l) => s + (l.type === 'reparation' ? benefice(l) : 0), 0)
    : 0
  const auClient = totalBenefice - surFacture

  const ajouterReparation = (t: Tarif) => {
    setMessage(null)
    setLignes((ls) => {
      const existante = ls.find((l) => l.type === 'reparation' && l.cle === t.cle)
      if (existante)
        return ls.map((l) =>
          l === existante && l.type === 'reparation' ? { ...l, quantite: l.quantite + 1 } : l,
        )
      return [...ls, { id: prochainId.current++, type: 'reparation', ...t, quantite: 1 }]
    })
  }

  const prixUsine = Math.max(0, Math.floor(Number(saisieUsine) || 0))
  const ajouterCustom = () => {
    if (prixUsine === 0) return
    setMessage(null)
    setLignes((ls) => [...ls, { id: prochainId.current++, type: 'custom', prixUsine }])
    setSaisieUsine('')
  }

  const retirer = (id: number) => setLignes((ls) => ls.filter((l) => l.id !== id))

  const changerQuantite = (id: number, quantite: number) =>
    setLignes((ls) =>
      ls.map((l) => (l.id === id && l.type === 'reparation' ? { ...l, quantite } : l)),
    )

  const valider = async () => {
    if (!supabase || lignes.length === 0 || matriculeManquant) return
    setBusy(true)
    const { data, error } = await supabase.rpc('enregistrer_ticket', {
      p_lignes: lignes.map((l) =>
        l.type === 'reparation'
          ? { type: 'reparation', cle: l.cle, quantite: l.quantite }
          : { type: 'custom', prix_usine: l.prixUsine },
      ),
      p_partenaire: partenaire?.id ?? null,
      p_matricule: partenaire?.matricule_requis ? matricule.trim() : null,
    })
    setBusy(false)
    if (error) {
      setMessage({ ok: false, texte: error.message })
      return
    }
    setMessage({
      ok: true,
      texte:
        partenaire && surFacture > 0
          ? `Ticket n° ${data} enregistré : ${dollars(surFacture)} sur la facture de ${partenaire.nom}` +
            (auClient > 0 ? `, ${dollars(auClient)} à facturer au client.` : '.')
          : `Ticket n° ${data} enregistré : ${dollars(totalBenefice)} de bénéfice.`,
    })
    setLignes([])
    setPartenaireId('')
    setMatricule('')
    setVersion((v) => v + 1)
  }

  return (
    <div className="colonnes">
      <div className="pile">
        <section className="panneau">
          <h2>Réparations et tombola</h2>
          <p className="aide">Un clic ajoute l'article au ticket, la quantité se règle dans le ticket.</p>
          <div className="boutons-reparation">
            {tarifs.map((t) => (
              <button key={t.cle} type="button" className="gros" onClick={() => ajouterReparation(t)}>
                <span>{t.libelle}</span>
                <strong>{dollars(t.prix)}</strong>
              </button>
            ))}
          </div>
        </section>

        <section className="panneau">
          <h2>Ticket de caisse</h2>
          {lignes.length === 0 ? (
            <p className="aide">Ticket vide.</p>
          ) : (
            <ul className="ticket avec-quantite">
              {lignes.map((l) => (
                <li key={l.id}>
                  <span>
                    {l.type === 'reparation'
                      ? l.libelle
                      : `Custom (usine ${dollars(l.prixUsine)})`}
                  </span>
                  {l.type === 'reparation' ? (
                    <Quantite
                      valeur={l.quantite}
                      onChange={(q) => changerQuantite(l.id, q)}
                      nom={l.libelle}
                    />
                  ) : (
                    <span />
                  )}
                  <strong>{dollars(benefice(l))}</strong>
                  <button
                    type="button"
                    className="secondaire petit"
                    onClick={() => retirer(l.id)}
                    aria-label="Retirer la ligne"
                  >
                    Retirer
                  </button>
                </li>
              ))}
            </ul>
          )}

          <label>
            Partenaire
            <select value={partenaireId} onChange={(e) => setPartenaireId(e.target.value)}>
              <option value="">Aucun (client normal)</option>
              {partenaires.map((p) => (
                <option key={p.id} value={p.id}>
                  {p.nom} (−{Number(p.remise_pct)} %)
                </option>
              ))}
            </select>
          </label>

          {partenaire?.matricule_requis && (
            <label>
              Matricule
              <input
                autoComplete="off"
                maxLength={30}
                value={matricule}
                onChange={(e) => setMatricule(e.target.value)}
                placeholder={`Matricule chez ${partenaire.nom}`}
              />
            </label>
          )}

          {surFacture > 0 && partenaire && (
            <dl className="resume">
              <dt>
                Sur la facture de {partenaire.nom} (remise {remise} %)
              </dt>
              <dd>{dollars(surFacture)}</dd>
            </dl>
          )}

          {(surFacture === 0 || auClient > 0) && (
            <>
              <dl className="resume">
                <dt>À facturer au client{partenaire && ` (remise ${remise} %)`}</dt>
                <dd>{dollars(auClient)}</dd>
              </dl>
              {totalUsine > 0 && (
                <p className="aide">
                  Coût total pour le client, prix d'usine compris :{' '}
                  {dollars(auClient + totalUsine)}
                </p>
              )}
            </>
          )}

          <div className="actions">
            <button
              type="button"
              className="valider"
              onClick={valider}
              disabled={busy || lignes.length === 0 || matriculeManquant}
            >
              Valider le ticket
            </button>
            <button
              type="button"
              className="secondaire"
              onClick={() => setLignes([])}
              disabled={busy || lignes.length === 0}
            >
              Tout vider
            </button>
          </div>
          {message && (
            <p className={`notice ${message.ok ? 'succes' : 'erreur'}`}>{message.texte}</p>
          )}
        </section>
      </div>

      <div className="pile">
        <section className="panneau">
          <h2>Custom</h2>
          <p className="aide">Commission du garage : {commissionPct} % du prix d'usine.</p>
          <label>
            Prix d'usine (donné par le script)
            <input
              type="number"
              inputMode="numeric"
              min={1}
              step={1}
              value={saisieUsine}
              onChange={(e) => setSaisieUsine(e.target.value)}
              onKeyDown={(e) => e.key === 'Enter' && ajouterCustom()}
              placeholder="0"
            />
          </label>
          <dl className="resume">
            <dt>Bénéfice à facturer</dt>
            <dd>{dollars(Math.round((prixUsine * commissionPct) / 100))}</dd>
          </dl>
          <div className="actions">
            <button type="button" onClick={ajouterCustom} disabled={prixUsine === 0}>
              Ajouter au ticket
            </button>
          </div>
        </section>

        <MonSalaire version={version} />
      </div>
    </div>
  )
}

// Pas de limite métier : ce plafond est un garde-fou contre une faute de frappe
// (même valeur que dans la fonction SQL enregistrer_ticket).
const QUANTITE_MAX = 1_000_000

/** Sélecteur de quantité du ticket : − / saisie directe / +, à partir de 1. */
function Quantite({
  valeur,
  onChange,
  nom,
}: {
  valeur: number
  onChange: (q: number) => void
  nom: string
}) {
  // Texte en cours de saisie : permet d'effacer le champ avant de retaper un nombre.
  const [saisie, setSaisie] = useState<string | null>(null)
  const borne = (n: number) => Math.min(QUANTITE_MAX, Math.max(1, Math.floor(n)))

  return (
    <div className="quantite" role="group" aria-label={`Quantité de ${nom}`}>
      <button
        type="button"
        className="secondaire rond petit"
        onClick={() => onChange(borne(valeur - 1))}
        disabled={valeur <= 1}
        aria-label="Une de moins"
      >
        −
      </button>
      <input
        type="number"
        inputMode="numeric"
        min={1}
        max={QUANTITE_MAX}
        step={1}
        value={saisie ?? valeur}
        onChange={(e) => {
          setSaisie(e.target.value)
          const n = Number(e.target.value)
          if (e.target.value !== '' && Number.isFinite(n) && n >= 1) onChange(borne(n))
        }}
        onFocus={(e) => e.target.select()}
        onBlur={() => setSaisie(null)}
        aria-label={`Quantité de ${nom}`}
      />
      <button
        type="button"
        className="secondaire rond petit"
        onClick={() => onChange(borne(valeur + 1))}
        disabled={valeur >= QUANTITE_MAX}
        aria-label="Une de plus"
      >
        +
      </button>
    </div>
  )
}

function MonSalaire({ version }: { version: number }) {
  const [s, setS] = useState<Salaire | null>(null)

  useEffect(() => {
    supabase?.rpc('mon_salaire').then(({ data, error }) => {
      if (error) console.error('Chargement du salaire impossible :', error.message)
      else setS(data as Salaire | null)
    })
  }, [version])

  if (!s) return null

  // Salaire minimum garanti + prime calculée automatiquement, sans plafond.
  return (
    <section className="panneau">
      <h2>Mon salaire cette semaine</h2>
      <dl className="resume sans-bordure">
        <dt>Salaire actuel</dt>
        <dd>{dollars(s.salaire + s.prime)}</dd>
      </dl>
      <div className="bornes">
        <span>Minimum garanti : {dollars(s.salaire)}</span>
        <span>
          Prime ({s.prime_pct} %) : + {dollars(s.prime)}
        </span>
      </div>
    </section>
  )
}
