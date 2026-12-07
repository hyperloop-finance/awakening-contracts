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
execFileSync('git',['diff','--exit-code','HEAD','--','src/testnet/TestOracle.sol','script/enable-usdg-markets.mjs'],{cwd:root,stdio:['ignore','ignore','pipe']});
execFileSync('forge',['build','--force'],{cwd:new URL('',root),env:{...process.env,FOUNDRY_PROFILE:'multichain'},stdio:['ignore','pipe','pipe']});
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


const usdg=json('deployments/test-usdg-arbitrum-sepolia.json');
const output=new URL('deployments/usdg-markets-arbitrum-sepolia.json',root);
let report;try{report=JSON.parse(readFileSync(output));}catch{report={chainId:id,sourceCommit,core:a.Awakening,loanToken:usdg.address,oracles:{},markets:[],transactions:[]};}
const save=()=>writeFileSync(output,JSON.stringify(report,null,2)+'\n');
const oracleArtifact=json('out-multichain/TestOracle.sol/TestOracle.json');
const template=m.markets.find(x=>x.purpose==='normal').market;
for(const [symbol,key,decimals,price,strike]of [['BTC','TestBTC',8,60000,40000],['TESLA','TestTesla',18,600,400],['NVIDIA','TestNVIDIA',18,150,100]]){
 let oracle=report.oracles[symbol]??(symbol==='BTC'?a.TestOracle:undefined);
 if(!oracle){const hash=await wallet(maker).deployContract({abi:oracleArtifact.abi,bytecode:oracleArtifact.bytecode.object,args:[maker.address,BigInt(price)*10n**BigInt(42-decimals)]});const receipt=await client.waitForTransactionReceipt({hash});if(receipt.status!=='success')throw Error('Oracle deployment failed');oracle=receipt.contractAddress;report.oracles[symbol]=oracle;report.transactions.push({action:'oracle '+symbol,hash});save();}
 const market={...template,loanToken:usdg.address,collateralParams:[{token:a[key],oracle}]};for(const k of ['maturity','maxStrike','penaltyPct'])market[k]=BigInt(market[k]);market.maxStrike=BigInt(strike)*10n**BigInt(42-decimals);
 // Use simulateContract return value: touchMarket computes the canonical CREATE2 market ID.
 const simulation=await client.simulateContract({account:maker,address:a.Awakening,abi:abi('Awakening'),functionName:'touchMarket',args:[market]});
 const actualId=simulation.result;
 if(!report.markets.some(x=>x.id.toLowerCase()===actualId.toLowerCase())){const hash=await wallet(maker).writeContract(simulation.request);const receipt=await client.waitForTransactionReceipt({hash});if(receipt.status!=='success')throw Error('Market creation failed');report.transactions.push({action:'touch '+symbol+'/USDG',hash});report.markets.push({id:actualId,label:symbol+' / USDG',purpose:'usdg',market:JSON.parse(JSON.stringify(market,(_,v)=>typeof v==='bigint'?v.toString():v))});save();}
}
console.log(JSON.stringify(report));
