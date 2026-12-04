import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { supabase } from '../lib/supabase'
import { date, dateHeure, dollars, entier } from '../lib/format'

const CLE_CODE = 'code_partenaire'

type Portail = {
  nom: string
  remise_pct: number
  matricule_requis: boolean
  semaine_id: number
  /** Total pas encore facturé par le garage. */
  en_attente: number
  /** Total déjà facturé. */
  facture: number
  semaines: { id: number; debut: string; fin: string | null; lignes: number; total: number }[]
  lignes: {
    id: number
    date: string
    ticket: number | null
    libelle: string
    quantite: number
    montant: number
    matricule: string | null
    semaine_id: number
    facture: boolean
  }[]
  classement: { matricule: string; semaine: number; total: number }[]
}

// Le stockage du navigateur peut être indisponible : le code est alors à ressaisir.
const lireCode = () => {
  try {
    return localStorage.getItem(CLE_CODE) ?? ''
  } catch {
    return ''
  }
}
const garderCode = (code: string) => {
  try {
    if (code) localStorage.setItem(CLE_CODE, code)
    else localStorage.removeItem(CLE_CODE)
  } catch {
    /* sans stockage, le code sera redemandé */
  }
}

/**
 * Espace d'un partenaire, ouvert sur la tablette avec le code d'accès donné par
 * le garage : factures, évolution semaine par semaine, détail et classement.
 * Il n'y a aucun compte : le code est conservé sur la tablette et réutilisable.
 */
export default function PortailPartenaire() {
  const [code, setCode] = useState(lireCode)
  const [saisie, setSaisie] = useState('')
  const [donnees, setDonnees] = useState<Portail | null>(null)
  const [erreur, setErreur] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)

  const charger = useCallback(async (c: string) => {
    if (!supabase || !c) return
    const { data, error } = await supabase.rpc('portail_partenaire', { p_code: c })
    if (error) {
      // Code refusé : on l'oublie. Autre erreur (réseau) : on garde le code et on réessaiera.
      if (/code invalide/i.test(error.message)) {
        garderCode('')
        setCode('')
        setDonnees(null)
        setErreur('Code invalide. Vérifiez-le auprès du garage.')
      } else {
        setErreur(error.message)
      }
      return
    }
    setErreur(null)
    setDonnees(data as Portail)
  }, [])

  useEffect(() => {
    if (!code) return
    charger(code)
    // Tablette laissée ouverte : les factures se remettent à jour toutes seules.
    const minuteur = setInterval(() => charger(code), 60_000)
    return () => clearInterval(minuteur)
  }, [code, charger])

  const valider = async (e: FormEvent) => {
    e.preventDefault()
    const c = saisie.trim().toUpperCase()
    setBusy(true)
    setErreur(null)
    garderCode(c)
    setCode(c)
    setSaisie('')
    setBusy(false)
  }

  const quitter = () => {
    garderCode('')
    setCode('')
    setDonnees(null)
    setErreur(null)
  }

  const retour = () => {
    window.location.hash = ''
  }

  if (!code || !donnees) {
    return (
      <main className="card connexion">
        <div className="plaque">
          <img
            src={`${import.meta.env.BASE_URL}logo.png`}
            alt="Speedcore Auto"
            width={1128}
            height={300}
          />
        </div>
        <h1>Espace partenaire</h1>
        {code && !erreur ? (
          <p className="aide">Chargement…</p>
        ) : (
          <form onSubmit={valider}>
            <p className="aide">Saisissez le code donné par le garage. Il est retenu sur cette tablette.</p>
            <label>
              Code d'accès
              <input
                className="code"
                autoComplete="off"
                autoCapitalize="characters"
                spellCheck={false}
                minLength={6}
                maxLength={6}
                value={saisie}
                onChange={(e) => setSaisie(e.target.value.toUpperCase())}
                required
              />
            </label>
            <button type="submit" disabled={busy}>
              Accéder à mes factures
            </button>
          </form>
        )}
        {erreur && <p className="notice erreur">{erreur}</p>}
        <button type="button" className="link" onClick={code ? quitter : retour}>
          {code ? 'Changer de code' : 'Connexion du garage'}
        </button>
      </main>
    )
  }

  const semaineCourante = donnees.semaines.find((s) => s.id === donnees.semaine_id)
  const maximum = Math.max(1, ...donnees.semaines.map((s) => s.total))
  const rangSemaine = (id: number) => (id === donnees.semaine_id ? 'En cours' : 'Clôturée')

  return (
    <div className="app">
      <header>
        <div className="marque">
          <span className="embleme">
            <img src={`${import.meta.env.BASE_URL}embleme.png`} alt="" width={44} height={44} />
          </span>
          <div>
            <h1 aria-label="Speedcore Auto">
              <b>S</b>peedcore <b>A</b>uto
            </h1>
            <p>Espace partenaire</p>
          </div>
        </div>
        <div className="compte">
          <span className="identite">
            <strong>{donnees.nom}</strong>
            <small>Remise de {Number(donnees.remise_pct)} %</small>
          </span>
          <button type="button" className="secondaire" onClick={() => charger(code)}>
            Actualiser
          </button>
          <button type="button" className="secondaire" onClick={quitter}>
            Quitter
          </button>
        </div>
      </header>

      <main>
        <div className="pile">
          {erreur && <p className="notice erreur">{erreur}</p>}

          <div className="tuiles">
            <div className="tuile">
              <span>Cette semaine</span>
              <strong>{dollars(semaineCourante?.total ?? 0)}</strong>
            </div>
            <div className="tuile">
              <span>En attente de facturation</span>
              <strong>{dollars(donnees.en_attente)}</strong>
            </div>
            <div className="tuile">
              <span>Déjà facturé</span>
              <strong>{dollars(donnees.facture)}</strong>
            </div>
          </div>

          <div className="colonnes">
            <section className="panneau">
              <h2>Évolution de la facture</h2>
              <ul className="evolution">
                {donnees.semaines.map((s) => (
                  <li key={s.id}>
                    <span>
                      {date(s.debut)}
                      <small className="discret">{rangSemaine(s.id)}</small>
                    </span>
                    <div className="jauge" aria-hidden="true">
                      <div style={{ width: `${(s.total / maximum) * 100}%` }} />
                    </div>
                    <strong>{dollars(s.total)}</strong>
                  </li>
                ))}
              </ul>
            </section>

            {donnees.matricule_requis && (
              <section className="panneau">
                <h2>Classement des réparations</h2>
                {donnees.classement.length === 0 ? (
                  <p className="aide">Aucune réparation enregistrée avec un matricule.</p>
                ) : (
                  <div className="table-scroll">
                    <table>
                      <thead>
                        <tr>
                          <th>#</th>
                          <th>Matricule</th>
                          <th className="num">Cette semaine</th>
                          <th className="num">Total</th>
                        </tr>
                      </thead>
                      <tbody>
                        {donnees.classement.map((c, i) => (
                          <tr key={c.matricule}>
                            <td>{i + 1}</td>
                            <td>
                              <strong>{c.matricule}</strong>
                            </td>
                            <td className="num">{entier(c.semaine)}</td>
                            <td className="num">
                              <strong>{entier(c.total)}</strong>
                            </td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </section>
            )}
          </div>

          <section className="panneau">
            <h2>Détail des factures</h2>
            {donnees.lignes.length === 0 ? (
              <p className="aide">Aucune ligne pour le moment.</p>
            ) : (
              <div className="table-scroll">
                <table>
                  <thead>
                    <tr>
                      <th>Date</th>
                      <th>Ticket</th>
                      {donnees.matricule_requis && <th>Matricule</th>}
                      <th>Prestation</th>
                      <th className="num">Montant</th>
                      <th>État</th>
                    </tr>
                  </thead>
                  <tbody>
                    {donnees.lignes.map((l) => (
                      <tr key={l.id}>
                        <td>{dateHeure(l.date)}</td>
                        <td>{l.ticket ?? '—'}</td>
                        {donnees.matricule_requis && <td>{l.matricule ?? '—'}</td>}
                        <td>
                          {l.libelle}
                          {l.quantite > 1 && ` × ${l.quantite}`}
                        </td>
                        <td className="num">{dollars(l.montant)}</td>
                        <td>{l.facture ? 'Facturé' : 'En attente'}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
            <p className="aide">
              Réparations et tickets de tombola, remise de {Number(donnees.remise_pct)} % déduite.
              Les customs sont réglés directement au garage.
            </p>
          </section>
        </div>
      </main>
    </div>
  )
}
