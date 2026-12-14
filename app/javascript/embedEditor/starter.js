import { locale } from '../utilities/locale';

export function starter() {
  return `<main>
  <h1>${locale('editor.palette')}</h1>
  <div id="colors"></div>
  <button>${locale('editor.shuffle')}</button>
</main>

<style>
  body {
    display: grid;
    place-items: center;
    min-height: 100vh;
    background: #f3f2fc;
    color: #262342;
  }
  main { width: min(85%, 420px); }
  h1 { letter-spacing: -0.05em; }
  #colors {
    display: flex;
    height: min(160px, 36vh);
    border-radius: 16px;
    overflow: hidden;
  }
  button {
    margin-top: 24px;
    padding: 12px 20px;
    border: 0;
    border-radius: 8px;
    background: #262342;
    color: white;
    font: inherit;
    cursor: pointer;
  }
</style>

<script>
  const colors = document.querySelector('#colors');
  function paint(hue) {
    colors.replaceChildren();
    for (let i = 0; i < 5; i++) {
      const bar = document.createElement('div');
      bar.style.flex = 1;
      bar.style.background =
        'hsl(' + (hue + i * 25) + ' 85% 68%)';
      colors.append(bar);
    }
  }
  paint(235);
  document.querySelector('button').onclick =
    () => paint(Math.random() * 360);
</script>`;
}
