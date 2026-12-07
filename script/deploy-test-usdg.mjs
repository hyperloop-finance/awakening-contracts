import {fileURLToPath} from 'node:url';
import {createRequire} from 'node:module';
import {readFileSync,writeFileSync} from 'node:fs';
import {execFileSync} from 'node:child_process';
const require=createRequire(new URL('../package.json',import.meta.url));
const {createPublicClient,createWalletClient,http,defineChain,zeroAddress,parseEther,hashStruct,parseSignature,encodeAbiParameters,parseAbiParameters,decodeEventLog,keccak256,toHex}=require('viem');
const {privateKeyToAccount}=require('viem/accounts');
const network='arbitrum-sepolia',id=421614;
if(process.argv[2]!=='--broadcast-testnet')throw Error('Explicit --broadcast-testnet required');
if(!['arbitrum-sepolia','robinhood-testnet'].includes(network))throw Error('Testnet only');
const root=new URL('../',import.meta.url),json=p=>JSON.parse(readFileSync(new URL(p,root)));
const m=json(`deployments/${network}-${id}.json`),a=m.contracts;
if(m.borrowTermsVersion!==2)throw Error('Expected v2');
const sourceCommit=execFileSync('git',['rev-parse','HEAD'],{cwd:root,encoding:'utf8'}).trim();
const remote=execFileSync('git',['ls-remote','origin','refs/heads/main'],{cwd:root,encoding:'utf8'}).trim().split(/\s/)[0];
if(sourceCommit!==remote)throw Error('Source must match pushed main');
execFileSync('git',['diff','--exit-code','HEAD','--','src/testnet/TestUSDG.sol','script/deploy-test-usdg.mjs'],{cwd:root,stdio:['ignore','ignore','pipe']});
execFileSync('forge',['build','src/testnet/TestUSDG.sol','--force'],{cwd:new URL('',root),env:{...process.env,FOUNDRY_PROFILE:'multichain'},stdio:['ignore','pipe','pipe']});
const password=readFileSync(new URL('.local-runtime/multichain-deployer/password',root),'utf8').trim();
const raw=execFileSync('cast',['wallet','decrypt-keystore','operator','--keystore-dir',fileURLToPath(new URL('.local-runtime/multichain-deployer',root))],{env:{...process.env,CAST_UNSAFE_PASSWORD:password},encoding:'utf8',stdio:['ignore','pipe','pipe']});
const key=raw.match(/(?:0x)?[a-fA-F0-9]{64}/)[0];const maker=privateKeyToAccount(key.startsWith('0x')?key:'0x'+key);
const rpc=id===421614?'https://sepolia-rollup.arbitrum.io/rpc':'https://rpc.testnet.chain.robinhood.com';
const chain=defineChain({id,name:network,nativeCurrency:{name:'Test Ether',symbol:'ETH',decimals:18},rpcUrls:{default:{http:[rpc]}},testnet:true});
const client=createPublicClient({chain,transport:http(rpc),pollingInterval:1000});
const wallet=account=>createWalletClient({account,chain,transport:http(rpc)});
const abi=n=>json(`abi-v2/${n}.json`);
const txs=[];async function tx(account,address,name,fn,args=[]){const {request}=await client.simulateContract({account,address,abi:abi(name),functionName:fn,args});const hash=await wallet(account).writeContract({...request,...await client.estimateFeesPerGas()});const r=await client.waitForTransactionReceipt({hash});if(r.status!=='success')throw Error('Reverted '+fn);txs.push({fn,hash});return r;}
if(await client.getChainId()!==id||maker.address.toLowerCase()!==m.deployer.toLowerCase())throw Error('Deployment signer mismatch');

const artifact=json('out-multichain/TestUSDG.sol/TestUSDG.json');
const file=new URL('deployments/test-usdg-arbitrum-sepolia.json',root);
let report;try{report=JSON.parse(readFileSync(file));}catch{report={chainId:id,sourceCommit,deployer:maker.address,claimAmount:'10000000',symbol:'tUSDG',decimals:6};}
const save=()=>writeFileSync(file,JSON.stringify(report,null,2)+'\n');
if(!report.deployTx){report.deployTx=await wallet(maker).deployContract({abi:artifact.abi,bytecode:artifact.bytecode.object});save();}
const receipt=await client.waitForTransactionReceipt({hash:report.deployTx});if(receipt.status!=='success')throw Error('Deployment reverted');
report.address=receipt.contractAddress;save();
if(!report.claimTx){const request=await client.simulateContract({account:maker,address:report.address,abi:artifact.abi,functionName:'faucet'});report.claimTx=await wallet(maker).writeContract(request.request);save();}
const claim=await client.waitForTransactionReceipt({hash:report.claimTx});if(claim.status!=='success')throw Error('Faucet reverted');
const balance=await client.readContract({address:report.address,abi:artifact.abi,functionName:'balanceOf',args:[maker.address]});
if(balance<10000000n*1000000n)throw Error('Claim balance mismatch');
report.verified=true;save();console.log(JSON.stringify({...report,balance:balance.toString()}));
