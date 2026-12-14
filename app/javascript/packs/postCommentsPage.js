import { embedGists } from '../utilities/gist';
import { initializeCodeBlockCopy } from '../utilities/codeBlockCopy';

const targetNode = document.querySelector('#comments-container');
targetNode && embedGists(targetNode);
initializeCodeBlockCopy(document);
