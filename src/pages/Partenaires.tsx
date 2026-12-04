import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { confirmer } from '../lib/confirmer'
import { dateHeure, dollars, nomAffiche } from '../lib/format'
import { useAuth } from '../auth/AuthProvider'
import type { Message, Partenaire } from '../lib/types'

type LigneFacture = {
  id: number
  created_at: string
  ticket_id: number | null
  partenaire_id: number
  libelle: string
  quantite: number
  benefice: number
  matricule: string | null
  employe: { nom: string | null; nom_complet: string | null } | null
  employe_nom: string | null
}

export default function Partenaires() {
  const { peut } = useAuth()
  const [partenaires, setPartenaires] = useState<Partenaire[]>([])
  const [lignes, setLignes] = useState<LigneFacture[]>([])
  // Codes d'accès tablette, lisibles par ceux qui gèrent les partenaires seulement.
  const [codes, setCodes] = useState<Record<number, string>>({})
  const [nom, setNom] = useState('')
  const [remiseNouveau, setRemiseNouveau] = useState('20')
  // Remises en cours de saisie, par partenaire, pas encore enregistrées.
  const [brouillons, setBrouillons] = useState<Record<number, string>>({})
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState<Message | null>(null)

  const charger = useCallback(async () => {
    if (!supabase) return
    const [p, v, c] = await Promise.all([
      supabase.from('partenaires').select('id, nom, actif, remise_pct, matricule_requis').order('nom'),
      supabase
        .from('ventes')
        .select(
          'id, created_at, ticket_id, partenaire_id, libelle, quantite, benefice, matricule, employe_nom, employe:profils(nom, nom_complet)',
        )
        .not('partenaire_id', 'is', null)
        // Les customs sont payés directement par le client : jamais sur la facture.
        .neq('type', 'custom')
        .is('facture_le', null)
        .order('created_at'),
      supabase.from('partenaire_codes').select('partenaire_id, code'),
    ])
    const err = p.error ?? v.error ?? c.error
    if (err) setMessage({ ok: false, texte: err.message })
    setPartenaires((p.data as Partenaire[] | null) ?? [])
    setLignes((v.data as unknown as LigneFacture[] | null) ?? [])
    setCodes(
      Object.fromEntries(
        ((c.data as { partenaire_id: number; code: string }[] | null) ?? []).map((x) => [
          x.partenaire_id,
          x.code,
        ]),
      ),
    )
  }, [])

  useEffect(() => {
    charger()
  }, [charger])

  const ajouter = async (e: FormEvent) => {
    e.preventDefault()
    if (!supabase) return
    setBusy(true)
    const { error } = await supabase
      .from('partenaires')
      .insert({ nom: nom.trim(), remise_pct: Number(remiseNouveau) })
    setBusy(false)
    if (error) {
      setMessage({
        ok: false,
        texte: error.code === '23505' ? 'Ce partenaire existe déjà.' : error.message,
      })
      return
    }
    setMessage(null)
    setNom('')
    setRemiseNouveau('20')
    charger()
  }

  const enregistrerRemise = async (p: Partenaire) => {
    if (!supabase) return
    const valeur = Number(brouillons[p.id])
    if (!Number.isFinite(valeur) || valeur < 0 || valeur > 100) {
      setMessage({ ok: false, texte: 'La remise doit être comprise entre 0 et 100 %.' })
      return
    }
    const { data, error } = await supabase
      .from('partenaires')
      .update({ remise_pct: valeur })
      .eq('id', p.id)
      .select('id')
    // Une mise à jour refusée par les droits ne renvoie pas d'erreur, juste zéro ligne.
    if (error || !data || data.length === 0) {
      setMessage({
        ok: false,
        texte: error?.message ?? 'Modification refusée : droits insuffisants.',
      })
      return
    }
    setMessage({
      ok: true,
      texte: `Remise de ${p.nom} : ${valeur} %. Elle s'applique aux prochains tickets.`,
    })
    setBrouillons(({ [p.id]: _ignore, ...reste }) => reste)
    charger()
  }

  const basculer = async (p: Partenaire) => {
    if (!supabase) return
    const { error } = await supabase.from('partenaires').update({ actif: !p.actif }).eq('id', p.id)
    if (error) setMessage({ ok: false, texte: error.message })
    charger()
  }

  const basculerMatricule = async (p: Partenaire) => {
    if (!supabase) return
    const { error } = await supabase
      .from('partenaires')
      .update({ matricule_requis: !p.matricule_requis })
      .eq('id', p.id)
    if (error) setMessage({ ok: false, texte: error.message })
    charger()
  }

  const nouveauCode = async (p: Partenaire) => {
    if (!supabase) return
    const ok = await confirmer({
      titre: 'Nouveau code d’accès',
      texte: `L'ancien code de ${p.nom} cessera de fonctionner : les tablettes devront saisir le nouveau.`,
      valider: 'Changer le code',
      danger: true,
    })
    if (!ok) return
    const { error } = await supabase.rpc('regenerer_code_partenaire', { p_id: p.id })
    setMessage(
      error
        ? { ok: false, texte: error.message }
        : { ok: true, texte: `Nouveau code créé pour ${p.nom}.` },
    )
    charger()
  }

  const marquerFacture = async (p: Partenaire, total: number) => {
    if (!supabase) return
    const ok = await confirmer({
      titre: 'Facture partenaire',
      texte: `Marquer ${dollars(total)} comme facturés à ${p.nom} ?`,
      valider: 'Marquer comme facturé',
    })
    if (!ok) return
    const { error } = await supabase.rpc('marquer_facture', { p_partenaire: p.id })
    setMessage(
      error
        ? { ok: false, texte: error.message }
        : { ok: true, texte: `Facture de ${p.nom} marquée comme envoyée.` },
    )
    charger()
  }

  const factures = partenaires
    .map((p) => {
      const ls = lignes.filter((l) => l.partenaire_id === p.id)
      return { p, ls, total: ls.reduce((s, l) => s + l.benefice, 0) }
    })
    .filter((f) => f.ls.length > 0)

  return (
    <div className="pile">
      {message && <p className={`notice ${message.ok ? 'succes' : 'erreur'}`}>{message.texte}</p>}

      <section className="panneau">
        <h2>Factures partenaires en attente</h2>
        {factures.length === 0 ? (
          <p className="aide">Aucune facture en attente.</p>
        ) : (
          factures.map(({ p, ls, total }) => (
            <details key={p.id}>
              <summary>
                {p.nom} · <strong>{dollars(total)}</strong> à facturer ({ls.length} ligne
                {ls.length > 1 ? 's' : ''})
              </summary>
              <div className="table-scroll">
                <table>
                  <thead>
                    <tr>
                      <th>Date</th>
                      <th>Ticket</th>
                      <th>Employé</th>
                      {p.matricule_requis && <th>Matricule</th>}
                      <th>Prestation</th>
                      <th className="num">Montant (remisé)</th>
                    </tr>
                  </thead>
                  <tbody>
                    {ls.map((l) => (
                      <tr key={l.id}>
                        <td>{dateHeure(l.created_at)}</td>
                        <td>{l.ticket_id ?? '—'}</td>
                        <td>{nomAffiche(l.employe, l.employe_nom)}</td>
                        {p.matricule_requis && <td>{l.matricule ?? '—'}</td>}
                        <td>
                          {l.libelle}
                          {l.quantite > 1 && ` × ${l.quantite}`}
                        </td>
                        <td className="num">{dollars(l.benefice)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              {peut('compta.globale') && (
                <div className="actions">
                  <button type="button" onClick={() => marquerFacture(p, total)}>
                    Marquer comme facturé
                  </button>
                </div>
              )}
            </details>
          ))
        )}
      </section>

      {peut('partenaires.gerer') && partenaires.length > 0 && (
        <section className="panneau">
          <h2>Accès des partenaires</h2>
          <p className="aide">
            Chaque partenaire ouvre l'adresse du site suivie de <strong>#partenaire</strong> sur sa
            tablette et saisit son code une seule fois. Le même code sert à toutes ses personnes.
          </p>
          <ul className="ticket acces-partenaires">
            {partenaires.map((p) => (
              <li key={p.id}>
                <span>{p.nom}</span>
                <strong className="code">{codes[p.id] ?? '—'}</strong>
                <label className="case">
                  <input
                    type="checkbox"
                    checked={p.matricule_requis}
                    onChange={() => basculerMatricule(p)}
                  />
                  Matricule demandé
                </label>
                <button type="button" className="secondaire petit" onClick={() => nouveauCode(p)}>
                  Nouveau code
                </button>
              </li>
            ))}
          </ul>
        </section>
      )}

      <section className="panneau">
        <h2>Partenaires</h2>
        {partenaires.length === 0 ? (
          <p className="aide">Aucun partenaire.</p>
        ) : (
          <ul className="ticket liste-partenaires">
            {partenaires.map((p) => {
              const saisie = brouillons[p.id]
              const modifiee = saisie !== undefined && Number(saisie) !== Number(p.remise_pct)
              return (
                <li key={p.id}>
                  <span>
                    {p.nom} <span className="discret">{p.actif ? 'Actif' : 'Désactivé'}</span>
                  </span>
                  {peut('partenaires.gerer') ? (
                    <div className="remise-edit">
                      <input
                        type="number"
                        inputMode="decimal"
                        min={0}
                        max={100}
                        step="any"
                        value={saisie ?? String(Number(p.remise_pct))}
                        onChange={(e) => setBrouillons((b) => ({ ...b, [p.id]: e.target.value }))}
                        onFocus={(e) => e.target.select()}
                        aria-label={`Remise de ${p.nom} en pourcentage`}
                      />
                      <span>%</span>
                      <button
                        type="button"
                        className="petit"
                        disabled={!modifiee}
                        onClick={() => enregistrerRemise(p)}
                      >
                        Enregistrer
                      </button>
                    </div>
                  ) : (
                    <strong>−{Number(p.remise_pct)} %</strong>
                  )}
                  {peut('partenaires.gerer') && (
                    <button type="button" className="secondaire petit" onClick={() => basculer(p)}>
                      {p.actif ? 'Désactiver' : 'Réactiver'}
                    </button>
                  )}
                </li>
              )
            })}
          </ul>
        )}
        {peut('partenaires.gerer') && (
          <form className="ligne-form" onSubmit={ajouter}>
            <label>
              Nouveau partenaire
              <input value={nom} onChange={(e) => setNom(e.target.value)} required />
            </label>
            <label className="champ-court">
              Remise (%)
              <input
                type="number"
                inputMode="decimal"
                min={0}
                max={100}
                step="any"
                value={remiseNouveau}
                onChange={(e) => setRemiseNouveau(e.target.value)}
                required
              />
            </label>
            <button type="submit" disabled={busy}>
              Ajouter
            </button>
          </form>
        )}
      </section>
    </div>
  )
}
