/**
 * Demande de confirmation affichée dans le site (remplace window.confirm).
 * Résout à true seulement si l'utilisateur clique sur le bouton de validation ;
 * « Annuler » ou la touche Échap résolvent à false.
 */
export function confirmer({
  titre,
  texte,
  valider,
  danger = false,
}: {
  titre: string
  texte: string
  /** Libellé du bouton de validation. */
  valider: string
  /** Action destructrice : bouton rouge. */
  danger?: boolean
}): Promise<boolean> {
  const creer = <K extends keyof HTMLElementTagNameMap>(balise: K, contenu = '') => {
    const element = document.createElement(balise)
    element.textContent = contenu
    return element
  }
  const dialogue = creer('dialog')
  dialogue.className = 'confirmation'

  // Un formulaire method="dialog" ferme la fenêtre et transmet la valeur du bouton.
  const formulaire = creer('form')
  formulaire.method = 'dialog'
  const actions = creer('div')
  actions.className = 'actions'
  const oui = creer('button', valider)
  oui.value = 'oui'
  if (danger) oui.className = 'danger'
  const non = creer('button', 'Annuler')
  non.value = 'non'
  non.className = 'secondaire'
  non.autofocus = true
  actions.append(oui, non)
  formulaire.append(creer('h2', titre), creer('p', texte), actions)
  dialogue.append(formulaire)
  document.body.append(dialogue)

  return new Promise((resoudre) => {
    dialogue.addEventListener('close', () => {
      dialogue.remove()
      resoudre(dialogue.returnValue === 'oui')
    })
    dialogue.showModal()
  })
}
