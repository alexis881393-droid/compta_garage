import { useEffect, useState } from 'react'
import { supabaseConfigured } from './lib/supabase'
import { useAuth } from './auth/AuthProvider'
import Login from './pages/Login'
import Caisse from './pages/Caisse'
import Compta from './pages/Compta'
import Reglages from './pages/Reglages'
import Globale from './pages/Globale'
import Partenaires from './pages/Partenaires'
import Equipe from './pages/Equipe'
import Employes from './pages/Employes'
import Charges from './pages/Charges'
import Icone from './components/Icone'
import Portail from './pages/Portail'

type Onglet =
  | 'caisse'
  | 'compta'
  | 'partenaires'
  | 'globale'
  | 'employes'
  | 'charges'
  | 'equipe'
  | 'reglages'

export default function App() {
  const { session, profil, loading, peut, signOut } = useAuth()
  const [onglet, setOnglet] = useState<Onglet>('caisse')
  // L'espace partenaire (tablette) s'ouvre sur l'adresse du site suivie de #partenaire.
  const [hash, setHash] = useState(window.location.hash)
  useEffect(() => {
    const maj = () => setHash(window.location.hash)
    window.addEventListener('hashchange', maj)
    return () => window.removeEventListener('hashchange', maj)
  }, [])

  if (!supabaseConfigured) {
    return (
      <main className="card">
        <h1>Speedcore Auto</h1>
        <p className="notice">
          Base de données non configurée : renseignez <code>VITE_SUPABASE_URL</code> et{' '}
          <code>VITE_SUPABASE_ANON_KEY</code> (voir <code>.env.example</code>).
        </p>
      </main>
    )
  }

  if (hash === '#partenaire') return <Portail />
  if (loading) return <main className="card">Chargement…</main>
  if (!session) return <Login />

  const onglets: { id: Onglet; nom: string; visible: boolean }[] = [
    { id: 'caisse', nom: 'Caisse', visible: peut('ventes.creer') },
    { id: 'compta', nom: 'Ventes', visible: Boolean(profil?.grade) },
    { id: 'charges', nom: 'Charges', visible: peut('compta.globale') },
    {
      id: 'partenaires',
      nom: 'Partenaires',
      visible: peut('partenaires.gerer') || peut('compta.globale'),
    },
    { id: 'employes', nom: 'Résultats employés', visible: peut('compta.globale') },
    { id: 'globale', nom: 'Compta globale', visible: peut('compta.globale') },
    { id: 'equipe', nom: 'Équipe', visible: peut('equipe.gerer') },
    { id: 'reglages', nom: 'Réglages', visible: peut('reglages.modifier') },
  ]
  const visibles = onglets.filter((o) => o.visible)
  const actif = visibles.find((o) => o.id === onglet) ?? visibles[0]
  const pseudo = profil?.nom ?? session.user.email?.split('@')[0] ?? ''

  return (
    <div className="app">
      <header>
        <div className="marque">
          <span className="embleme">
            <img src={`${import.meta.env.BASE_URL}embleme.png`} alt="" width={44} height={44} />
          </span>
          <div>
            {/* Initiales en bronze, comme sur le logo */}
            <h1 aria-label="Speedcore Auto">
              <b>S</b>peedcore <b>A</b>uto
            </h1>
            <p>Comptabilité du garage</p>
          </div>
        </div>
        <div className="compte">
          <span className="avatar" aria-hidden="true">
            {pseudo.charAt(0).toUpperCase()}
          </span>
          <span className="identite">
            <strong>{pseudo}</strong>
            <small>{profil?.grade?.nom ?? 'Sans grade'}</small>
          </span>
          <button
            type="button"
            className="secondaire rond"
            onClick={signOut}
            aria-label="Se déconnecter"
            title="Se déconnecter"
          >
            <Icone nom="sortie" />
          </button>
        </div>
      </header>

      {!actif ? (
        <p className="notice">
          Aucun grade attribué. Un administrateur doit vous en attribuer un pour accéder aux
          fonctions.
        </p>
      ) : (
        <>
          <nav>
            {visibles.map((o) => (
              <button
                key={o.id}
                type="button"
                className={o.id === actif.id ? 'onglet actif' : 'onglet'}
                aria-current={o.id === actif.id ? 'page' : undefined}
                onClick={() => setOnglet(o.id)}
              >
                <Icone nom={o.id} />
                {o.nom}
              </button>
            ))}
          </nav>
          <main key={actif.id}>
            {actif.id === 'caisse' && <Caisse />}
            {actif.id === 'compta' && <Compta />}
            {actif.id === 'partenaires' && <Partenaires />}
            {actif.id === 'globale' && <Globale />}
            {actif.id === 'employes' && <Employes />}
            {actif.id === 'charges' && <Charges />}
            {actif.id === 'equipe' && <Equipe />}
            {actif.id === 'reglages' && <Reglages />}
          </main>
        </>
      )}
    </div>
  )
}
