import { dollars, entier } from '../lib/format'
import type { Resume } from '../lib/types'

/** Calcul en cascade : bénéfice, charges, primes, reste au garage. */
export function CascadeCompta({ resume: r }: { resume: Resume }) {
  return (
    <section className="panneau">
      <h2>Compta globale</h2>
      <dl className="cascade">
        <dt>Bénéfice réparations</dt>
        <dd>{dollars(r.benefice_reparations)}</dd>
        {(r.benefice_tombola ?? 0) > 0 && (
          <>
            <dt>Tickets de tombola</dt>
            <dd>{dollars(r.benefice_tombola ?? 0)}</dd>
          </>
        )}
        <dt>Commissions custom</dt>
        <dd>{dollars(r.benefice_customs)}</dd>
        <dt className="fort">Bénéfice</dt>
        <dd className="fort">{dollars(r.benefice)}</dd>
        <dt>− Charges saisies</dt>
        <dd>{dollars(r.charges_saisies)}</dd>
        <dt>− Salaires</dt>
        <dd>{dollars(r.salaires)}</dd>
        {/* Semaines archivées avant la suppression de l'impôt : on le montre pour que le total tombe juste. */}
        {(r.impot ?? 0) > 0 && (
          <>
            <dt>− Impôt</dt>
            <dd>{dollars(r.impot ?? 0)}</dd>
          </>
        )}
        <dt className="fort">Bénéfice net</dt>
        <dd className="fort">{dollars(r.reste)}</dd>
        <dt>− Primes</dt>
        <dd>{dollars(r.primes)}</dd>
        {r.holding !== undefined && r.apres_primes !== undefined && (
          <>
            <dt className="fort">Reste après primes</dt>
            <dd className="fort">{dollars(r.apres_primes)}</dd>
            <dt>− Holding ({Number(r.holding_pct ?? 0)} %)</dt>
            <dd>{dollars(r.holding)}</dd>
          </>
        )}
        <dt className="fort">Reste au garage</dt>
        <dd className="fort">{dollars(r.solde)}</dd>
      </dl>
      <p className="aide">Prix d'usine cumulé des customs (hors garage) : {dollars(r.prix_usine)}</p>
    </section>
  )
}

/** Une ligne par employé : bénéfice rapporté, salaire, prime, total à verser. */
export function TableEmployes({ resume: r }: { resume: Resume }) {
  return (
    <section className="panneau">
      <h2>Résultats par employé</h2>
      {r.employes.length === 0 ? (
        <p className="aide">Aucun employé.</p>
      ) : (
        <div className="table-scroll">
          <table>
            <thead>
              <tr>
                <th>Employé</th>
                <th>Grade</th>
                <th className="num">Score social</th>
                <th className="num">Lignes</th>
                <th className="num">Bénéfice</th>
                <th className="num">Salaire</th>
                <th className="num">Prime</th>
                <th className="num">Total à verser</th>
              </tr>
            </thead>
            <tbody>
              {r.employes.map((e) => (
                <tr key={e.id}>
                  <td>
                    {e.nom_reel ?? e.nom ?? '—'}
                    {e.nom_reel && e.nom && <span className="discret"> ({e.nom})</span>}
                  </td>
                  <td>{e.grade ?? '—'}</td>
                  <td className="num">{entier(e.score)}</td>
                  <td className="num">{e.nb_ventes}</td>
                  <td className="num">{dollars(e.benefice)}</td>
                  <td className="num">{dollars(e.salaire)}</td>
                  <td className="num">
                    {dollars(e.prime)} <span className="discret">({e.prime_pct} %)</span>
                  </td>
                  <td className="num">
                    <strong>{dollars(e.salaire + e.prime)}</strong>
                  </td>
                </tr>
              ))}
            </tbody>
            <tfoot>
              <tr>
                <td colSpan={4}>Total</td>
                <td className="num">{dollars(r.employes.reduce((s, e) => s + e.benefice, 0))}</td>
                <td className="num">{dollars(r.salaires)}</td>
                <td className="num">{dollars(r.primes)}</td>
                <td className="num">
                  <strong>{dollars(r.salaires + r.primes)}</strong>
                </td>
              </tr>
            </tfoot>
          </table>
        </div>
      )}
    </section>
  )
}

/**
 * Semaine archivée : compta, employés et charges figés à la clôture.
 * `sansCharges` masque la liste figée quand l'appelant affiche déjà le détail
 * des charges lu dans la base (avec date et auteur).
 */
export default function ResumeSemaine({
  resume,
  sansCharges = false,
}: {
  resume: Resume
  sansCharges?: boolean
}) {
  return (
    <>
      <CascadeCompta resume={resume} />
      <TableEmployes resume={resume} />
      {!sansCharges && resume.charges.length > 0 && (
        <section className="panneau">
          <h2>Charges saisies</h2>
          <ul className="ticket">
            {resume.charges.map((c) => (
              <li key={c.id}>
                <span>{c.libelle}</span>
                <strong>{dollars(c.montant)}</strong>
              </li>
            ))}
          </ul>
        </section>
      )}
    </>
  )
}
