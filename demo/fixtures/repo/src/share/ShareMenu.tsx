export function ShareMenu({ close }: { close: () => void }) {
  return (
    <button onMouseLeave={close}>
      <Menu items={["Lien public", "Lecture seule", "Inviter"]} />
    </button>
  );
}
